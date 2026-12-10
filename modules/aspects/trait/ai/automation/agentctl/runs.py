"""Delegated Run 的记录与占用登记。

  .infra-agent/<job>/state/runs/<run>/run.json   这个 Run 的状态。Run 目录也是只读 Run 唯一可写的地方
  .infra-agent/occupancy/<job>-<run>.json        占用登记，该 Root 下所有 Job 共用

占用是否仍被持有以 run.json 里的状态为准，登记文件只是索引：只读的 Run 在沙箱里只能写自己的
Run 目录，所以释放由沙箱之外的动作在 reconcile 时完成。
"""
import time
import uuid
from pathlib import Path

from . import launch, records, rex, store
from .context import Refused

HOLDING = {"running", "blocked", "interrupted"}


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


def _acquire(job, run, access):
    root = job["root"]
    held = occupancy(root)
    blockers = [o for o in held if access == "write" or o["access"] == "write"]
    if blockers:
        who = "、".join(f"{o['job']}/{o['run']}（{o['access']}）" for o in blockers)
        raise Refused(
            f"这个 Root 正被占用：{who}。一个 Root 同时要么若干读的 Run，要么只有一个写的 Run。"
            "等它们回报后再委派，或先 close 掉不再需要的 Run。"
        )
    store.write(_occupancy_dir(root) / f"{job['job']}-{run}.json", {
        "job": job["job"], "run": run, "host": job["host"], "access": access,
        "run_dir": str(run_dir(job, run)), "since": time.time(),
    })


def spawn(ctx, job, *, role, workdir, ticket, label=None):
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
    records.ensure(ctx, job)

    with store.locked(records.agent_dir(root)):
        m = records.manifest(job)
        run = f"r{m.get('next_run', 2)}"
        m["next_run"] = int(run[1:]) + 1
        store.write(records.manifest_path(job), m)

        rdir = run_dir(job, run)
        session = str(uuid.uuid4())
        record = {
            "run": run, "job": job["job"], "role": role, "access": spec["access"],
            "status": "running", "round": 1, "workdir": str(workdir), "session": session,
            "ticket": ticket, "started": time.time(), "reports": [],
        }
        save(job, record)
        try:
            _acquire(job, run, spec["access"])
        except Refused:
            record["status"] = "closed"
            save(job, record)
            raise

    prompt = (
        f"你是 Job {job['job']} 的 Delegated Run {run}，Role 是 {role}。\n"
        f"Root：{root}\nWorkdir：{workdir}\n本 Run 的目录：{rdir}\n\n{ticket}"
    )
    argv = launch.command(entry, role, session=session, prompt=prompt,
                          root=str(root), workdir=str(workdir), run_dir=str(rdir))
    cwd = rdir if spec["cwd"] == "run_dir" else workdir
    title = f"{role}·{label or ticket.splitlines()[0][:24]}"
    record["window"], record["block"] = rex.new_window(
        title, cwd=cwd, argv=argv, env={
            "INFRA_AGENT_JOB": job["job"], "INFRA_AGENT_RUN": run,
            "INFRA_AGENT_ROOT": str(root),
        })
    save(job, record)
    records.journal(job, "run-spawned", run=run, role=role, access=spec["access"])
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
    evidence = rdir / f"report-{record['round']}.md"
    evidence.write_text(body)
    record["status"] = verdict
    record["reports"].append({
        "round": record["round"], "verdict": verdict,
        "evidence": str(evidence), "time": time.time(),
    })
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
