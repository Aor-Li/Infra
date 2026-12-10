"""Delegated Run 的记录与占用登记。

  .infra-agent/<job>/state/runs/<run>/run.json   这个 Run 的状态。Run 目录也是只读 Run 唯一可写的地方
  .infra-agent/occupancy/<job>-<run>.json        占用登记，该 Root 下所有 Job 共用

占用是否仍被持有以 run.json 里的状态为准，登记文件只是索引：只读的 Run 在沙箱里只能写自己的
Run 目录，所以释放由沙箱之外的动作在 reconcile 时完成。
"""
import time
import uuid
from pathlib import Path

from . import guards, launch, records, repos, rex, store
from .context import Refused

HOLDING = {"running", "blocked", "interrupted"}
ENDED = {"exited", "closed"}  # 进程已经不在，对话续不上


def run_dir(job, run):
    return records.job_dir(job) / "state" / "runs" / run


def load(job, run):
    return store.read(run_dir(job, run) / "run.json")


def save(job, record):
    store.write(run_dir(job, record["run"]) / "run.json", record)


def all_of(job):
    d = records.job_dir(job) / "state" / "runs"
    found = [store.read(p / "run.json") for p in d.iterdir()] if d.exists() else []
    return sorted((r for r in found if r), key=lambda r: int(r["run"][1:]))


def _occupancy_dir(root):
    return records.agent_dir(root) / "occupancy"


def occupancy(root):
    """当前有效的占用登记。顺带清掉状态已不再持有的那些。调用者要持有 Root 的锁。"""
    d = _occupancy_dir(root)
    held = []
    for p in sorted(d.glob("*.json")) if d.exists() else []:
        entry = store.read(p)
        run = store.read(Path(entry["run_dir"]) / "run.json")
        if run and run["status"] in HOLDING:
            held.append(entry)
        else:
            p.unlink()
    return held


def _require_free(root, access):
    """这个 Root 现在能不能再容纳一个 access 的 Run。先于任何记录检查：被拒绝的委派不留痕迹。"""
    blockers = [o for o in occupancy(root) if access == "write" or o["access"] == "write"]
    if blockers:
        who = "、".join(f"{o['job']}/{o['run']}（{o['access']}）" for o in blockers)
        raise Refused(
            f"这个 Root 正被占用：{who}。一个 Root 同时要么若干读的 Run，要么只有一个写的 Run。"
            "等它们回报后再委派，或先 close 掉不再需要的 Run。"
        )


def _acquire(job, run, access):
    """写下占用登记。调用者已经用 _require_free 检查过，并且把 Run 的状态存成了 running。"""
    root = job["root"]
    store.write(_occupancy_dir(root) / f"{job['job']}-{run}.json", {
        "job": job["job"], "run": run, "host": job["host"], "access": access,
        "run_dir": str(run_dir(job, run)), "since": time.time(),
    })


def _require_clean(snap):
    """委派写之前：已跟踪文件的未提交修改或暂存内容会和 Delegated Run 的提交混在一起，拒绝。"""
    if not snap["dirty"]:
        return
    lines = [
        f"  {repo}：{'、'.join(files[:5])}{' 等' if len(files) > 5 else ''}"
        for repo, files in sorted(snap["dirty"].items())
    ]
    raise Refused(
        "委派写的 Run 之前工作区必须干净，这些仓有已跟踪文件的未提交修改或暂存内容：\n"
        + "\n".join(lines) + "\n先提交或 stash，再重试。"
    )


def _round(root, access, number, ticket):
    """一轮开始时的记录：票据和各仓此刻的状态。写的 Run 先过干净检查。"""
    snap = repos.snapshot(root)
    if access == "write":
        _require_clean(snap)
    return {"round": number, "started": time.time(), "ticket": ticket, **snap}


def spawn(ctx, job, *, role, workdir, ticket, label=None, over_limit=False):
    if role not in job["delegates"]:
        allowed = "、".join(job["delegates"]) or "无"
        raise Refused(f"这个 Run 不能委派 Role {role}。可委派的：{allowed}")
    root = Path(job["root"])
    workdir = Path(workdir).resolve()
    if workdir != root and root not in workdir.parents:
        raise Refused(f"Workdir {workdir} 不在 Root {root} 之内。")
    if not ctx.in_rex:
        raise Refused("spawn 需要在 Rex 里运行：Delegated Run 要开在 Rex 的标签页里。")

    _, entry = launch.harness_entry(ctx.catalog, job["harness"])
    spec = launch.role_entry(entry, role)
    access = spec["access"]
    devenv, wrap = launch.activation(ctx, workdir)
    records.ensure(ctx, job)

    with store.locked(records.agent_dir(root)):
        m = records.manifest(job)
        live = sum(r["status"] not in ENDED for r in all_of(job))
        over = guards.check(ctx, m, live=live, over_limit=over_limit)
        _require_free(root, access)
        first = _round(root, access, 1, ticket)

        run = f"r{m.get('next_run', 2)}"
        m["next_run"] = int(run[1:]) + 1
        guards.count(m)
        store.write(records.manifest_path(job), m)

        rdir = run_dir(job, run)
        session = str(uuid.uuid4())
        record = {
            "run": run, "job": job["job"], "role": role, "access": access,
            "status": "running", "round": 1, "workdir": str(workdir), "session": session,
            "ticket": ticket, "started": first["started"], "devenv": devenv,
            "rounds": [first], "reports": [],
        }
        save(job, record)
        _acquire(job, run, access)

    prompt = (
        f"你是 Job {job['job']} 的 Delegated Run {run}，Role 是 {role}。\n"
        f"Root：{root}\nWorkdir：{workdir}\n本 Run 的目录：{rdir}\n"
        + ("注意：工作区有未提交的修改，这次看到的是未提交状态，回报里请写明。\n" if first["dirty"] else "")
        + f"\n{ticket}"
    )
    argv = wrap + launch.command(entry, role, session=session, prompt=prompt,
                                 root=str(root), workdir=str(workdir), run_dir=str(rdir))
    cwd = rdir if spec["cwd"] == "run_dir" else workdir
    title = f"{role}·{label or ticket.splitlines()[0][:24]}"
    record["window"], record["block"] = rex.new_window(
        title, cwd=cwd, argv=argv, env={
            "INFRA_AGENT_JOB": job["job"], "INFRA_AGENT_RUN": run,
            "INFRA_AGENT_ROOT": str(root),
        })
    save(job, record)
    records.journal(job, "run-spawned", run=run, role=role, access=access)
    if over:
        records.journal(job, "over-limit", run=run, action="spawn", guards=over)
    return record


def send(ctx, job, run, message, over_limit=False):
    """把指令发给一个已经回报过的 Run。对 done / failed 是新的一轮：重新取占用登记、重新做干净检查
    和 HEAD 记录，轮次加一。对 blocked / interrupted 是答复，仍在原来那一轮、占用登记一直持有。
    两种情况它都回到 running，必须再次 report。"""
    reconcile(ctx, job)
    root = job["root"]
    with store.locked(records.agent_dir(root)):
        record = load(job, run)
        if record is None:
            raise Refused(f"Job {job['job']} 里没有 Run {run}。")
        before = record["status"]
        if before == "running":
            raise Refused(
                f"Run {run} 还在 running，不接受 send。等它回报；它停在权限确认框上时，"
                "由用户到它的标签页里回答。"
            )
        if before in ENDED or rex.pane_state(record.get("block")) != "alive":
            raise Refused(
                f"Run {run} 的进程已经不在（{before}），对话续不上。用 spawn 开一个新的 Run，"
                "票据里写明上一轮的结论在哪个证据文件。"
            )
        over, new_round = [], before in ("done", "failed")
        if new_round:
            m = records.manifest(job)
            over = guards.check(ctx, m, round=record["round"], over_limit=over_limit)
            _require_free(root, record["access"])
            record["rounds"].append(_round(root, record["access"], record["round"] + 1, message))
            guards.count(m)
            store.write(records.manifest_path(job), m)
            record["round"] += 1
        record["status"] = "running"
        save(job, record)
        if new_round:
            _acquire(job, run, record["access"])

    head = (f"Main Run 发来第 {record['round']} 轮的指令" if new_round else "Main Run 的答复")
    try:
        rex.send(record["block"], f"{head}，做完后再次执行 infra agent report：\n\n{message}")
    except Refused:
        if new_round:
            record["rounds"].pop()
            record["round"] -= 1
        record["status"] = before
        save(job, record)
        raise
    records.journal(job, "run-sent", run=run, round=record["round"], new_round=new_round)
    if over:
        records.journal(job, "over-limit", run=run, action="send", guards=over)
    return record


def report(root, job_id, run, verdict, body):
    """Delegated Run 回报这一轮的结果。只写它自己的 Run 目录（见本文件开头）。"""
    rdir = records.agent_dir(root) / job_id / "state" / "runs" / run
    record = store.read(rdir / "run.json")
    if record is None:
        raise Refused(f"找不到 Run {job_id}/{run} 的记录：{rdir}")
    if record["status"] != "running":
        raise Refused(
            f"Run {run} 当前是 {record['status']}，不在 running，不能回报。"
            "如果 Main Run 发来了新的指令，新一轮开始后再回报。"
        )
    earlier = sum(r["round"] == record["round"] for r in record["reports"])  # 同一轮里 blocked 之后再回报
    suffix = f"-{earlier + 1}" if earlier else ""
    evidence = rdir / f"report-{record['round']}{suffix}.md"
    evidence.write_text(body)
    entry = {
        "round": record["round"], "verdict": verdict,
        "evidence": str(evidence), "time": time.time(),
    }
    if record["access"] == "write":
        # 实际改动以这里的对比为准，回报正文只是补充
        now = repos.snapshot(root)
        entry["changes"] = {
            "repos": repos.moved(record["rounds"][-1]["heads"], now["heads"]),
            "uncommitted": sorted(now["dirty"]),
        }
    record["status"] = verdict
    record["reports"].append(entry)
    store.write(rdir / "run.json", record)
    return record


def reconcile(ctx, job):
    """沙箱之外的动作在读记录前先对账：进程消失而没有回报的 Run 记为 exited，
    只读 Run 自己写下的回报补记进 journal，失效的占用登记清掉。"""
    root = job["root"]
    if not records.manifest_path(job).exists():
        return
    owner = job["host"] == ctx.host
    with store.locked(records.agent_dir(root)):
        m = records.manifest(job)
        seen = m.setdefault("journaled_reports", {})
        for record in all_of(job):
            run = record["run"]
            if owner and record["status"] == "running" and record.get("block"):
                if rex.pane_state(record["block"]) != "alive":
                    record = load(job, run)  # 可能刚好在这一刻回报了
                    if record["status"] == "running":
                        record["status"] = "exited"
                        save(job, record)
                        records.journal(job, "run-exited", run=run)
            for report in record["reports"][seen.get(run, 0):]:
                records.journal(job, "run-reported", run=run,
                                verdict=report["verdict"], round=report["round"])
            seen[run] = len(record["reports"])
        store.write(records.manifest_path(job), m)
        occupancy(root)


def wait(ctx, job, run_ids, timeout=None):
    """阻塞到任一指定的 Run 离开 running，或超时。返回值只是提示，以 show 的记录为准。"""
    known = {r["run"] for r in all_of(job)}
    missing = [r for r in run_ids if r not in known]
    if missing:
        raise Refused(f"这个 Job 里没有 Run {'、'.join(missing)}。已有的：{'、'.join(sorted(known)) or '无'}")
    poll = float(ctx.environ.get("INFRA_AGENT_POLL", "2"))
    deadline = None if timeout is None else time.monotonic() + timeout
    while True:
        reconcile(ctx, job)
        changed = [
            {"run": r["run"], "status": r["status"]}
            for r in all_of(job) if r["run"] in run_ids and r["status"] != "running"
        ]
        if changed:
            return {"changed": changed, "timeout": False}
        if deadline is not None and time.monotonic() >= deadline:
            return {"changed": [], "timeout": True}
        time.sleep(poll)


def review_state(job, records_of_job):
    """给只读的 Run 标出它审的是不是未提交状态、是否已过期。只用于显示，不写回记录。

    过期：这一轮开始之后，该 Root 又有写的 Run 开始过一轮（不分 Job），或者某个仓的 HEAD 已经变了
    （Main Run 自己的提交不经过占用登记，只能从 HEAD 看出来）。
    """
    root = job["root"]
    now = None
    writers = []
    for p in records.agent_dir(root).glob("*/state/runs/*/run.json"):
        other = store.read(p)
        if other and other["access"] == "write":
            writers += [(other, r["started"]) for r in other.get("rounds", [])]
    for record in records_of_job:
        if record["access"] != "read" or not record.get("rounds"):
            continue
        base = record["rounds"][-1]
        now = repos.heads(root) if now is None else now
        stale = sorted({
            f"之后有写的 Run 运行过：{w['job']}/{w['run']}"
            for w, started in writers if started > base["started"]
        })
        stale += [
            f"{c['repo']} 的 HEAD 已从 {repos.short(c['from'])} 变为 {repos.short(c['to'])}"
            for c in repos.moved(base["heads"], now)
        ]
        record["review"] = {"uncommitted": bool(base["dirty"]), "stale": stale}
    return records_of_job


def holding(job):
    return [r for r in all_of(job) if r["status"] in HOLDING]


def close(ctx, job, run_ids, force=False):
    """关闭 Delegated Run 的 pane。关闭后它的对话上下文不能再续上。"""
    reconcile(ctx, job)
    targets = []
    for run in run_ids:
        record = load(job, run)
        if record is None:
            raise Refused(f"Job {job['job']} 里没有 Run {run}。")
        if record["status"] == "running" and not force:
            raise Refused(
                f"Run {run} 还在 running。等它回报，或加 --force 终止它（它这一轮的工作不会有回报）。"
            )
        targets.append(record)
    for record in targets:
        end(job, record, "closed")
    with store.locked(records.agent_dir(job["root"])):
        occupancy(job["root"])


def end(job, record, status):
    if record["status"] == "closed":
        return
    if record.get("window"):
        rex.close_window(record["window"])
    record["status"] = status
    save(job, record)
    records.journal(job, f"run-{status}", run=record["run"])


def unlock_preview(root):
    d = _occupancy_dir(root)
    return [store.read(p) for p in sorted(d.glob("*.json"))] if d.exists() else []


def unlock(root):
    """强制清除这个 Root 的占用登记和 Task 锁，不看状态、不看归属主机。"""
    from . import tasks
    with store.locked(records.agent_dir(root)):
        for p in _occupancy_dir(root).glob("*.json"):
            p.unlink()
        held = store.read(tasks.lock_path(root))
        if held:
            mp = records.agent_dir(root) / held["job"] / "state" / "manifest.json"
            m = store.read(mp)
            if m and m["tasks"]:
                m["tasks"][-1].update(status="abandoned", ended=time.time(), unlocked=True)
                store.write(mp, m)
            tasks.lock_path(root).unlink()
