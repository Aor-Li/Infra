"""Delegated Run 的状态与占用登记在本代 meta；回报从 Run 的材料目录原子发布。"""
import time
import uuid
from pathlib import Path

from . import accounts, generation, guards, jobs, launch, records, repos, restore, rex, store
from .context import Refused

REPORT_PROTOCOL = """做完后执行 `infra agent report <done|failed|blocked>`，正文从标准输入给出，先写结论，再列证据。
done 表示票据完成，failed 表示没能完成，blocked 表示需要委派者答复。范围不清、需要对方决定，
或操作被拒绝而无法继续时，按 blocked 回报并写明缘由；不要换写法绕过。
回报后留在原地；收到新指令或答复，做完后再次 report。"""

HOLDING = {"running", "blocked", "interrupted"}
ENDED = {"exited", "closed"}  # 进程已经不在，对话续不上


def run_dir(job, run):
    return records.job_dir(job) / "runs" / run


def meta_run(job, run):
    return records.manifest_path(job).parent / "runs" / run


def load(job, run):
    return overlay(job, store.read(meta_run(job, run) / "run.json"))


def save(job, record):
    store.write(meta_run(job, record["run"]) / "run.json", record)


def all_of(job):
    d = records.manifest_path(job).parent / "runs"
    # 只认带 run.json 的子目录：只读 Run 的沙箱会在 Run 目录的上一级留下占位文件（实测是 .mcp.json）。
    found = [overlay(job, store.read(p)) for p in d.glob("*/run.json")] if d.exists() else []
    return sorted((r for r in found if r), key=lambda r: int(r["run"][1:]))


def session_of(job, record):
    """这个 Run 的 harness 会话编号。程序预定的在记录里；由 harness 回报的（见 launch.new_session）
    写在 Run 目录的 session.json 里，以后者为准。"""
    told = store.read(meta_run(job, record["run"]) / "session.json")
    return (told or {}).get("session") or record.get("session")


def set_session(job, run, session):
    """在启动时捕获的代目录记录会话编号。"""
    store.write(meta_run(job, run) / "session.json", {"session": session})


def alive(record):
    """这个 Run 的 harness 进程还在不在。pane 还在不说明问题：Rex 重启后 pane 回来了，里面可能只是 shell。
    标签页刚开出来、进程还没登记的那一小段时间里，只能看 pane。"""
    if record.get("proc"):
        return jobs.process_alive(record["proc"])
    return rex.pane_state(record.get("block")) == "alive"


ATTENTION = {
    "permission": "停在权限确认框上，只能由用户到它的 pane 里回答",
    "failure": "因 API 错误停下（可能是额度耗尽），需要用户到它的 pane 里处理",
}


def _attention_path(rdir):
    return Path(rdir) / "attention.json"


def set_attention(job, run, reason):
    """更新本代的 attention 标记。reason 为 None 表示清除。"""
    path = _attention_path(meta_run(job, run))
    if reason is None:
        path.unlink(missing_ok=True)
    elif path.parent.is_dir():
        store.publish(path, {"reason": reason, "since": time.time()})


def attention(job, record):
    """running 的 Run 此刻是否在等用户。只对 running 有意义：回报之后它等的是 Main Run。"""
    if record["status"] != "running":
        return None
    found = store.read(_attention_path(meta_run(job, record["run"])))
    if not found:
        return None
    return {**found, "about": ATTENTION.get(found["reason"], found["reason"]),
            "block": record.get("block")}


def with_attention(job, records_of_job):
    """只用于显示，不写回记录。"""
    for record in records_of_job:
        found = attention(job, record)
        if found:
            record["attention"] = found
    return records_of_job


def observed_status(ctx, host, record):
    if host != ctx.host or ctx.environ.get("INFRA_AGENT_ELSEWHERE"):
        record["liveness"] = "存活未核实"
    elif not record.get("closing") and record["status"] == "running" and (record.get("proc") or record.get("block")) and not alive(record):
        record.update(status="exited", liveness="进程已不在，尚未对账")


def display(ctx, job, records_of_job):
    for record in records_of_job:
        observed_status(ctx, job["host"], record)
    for record in records_of_job:
        record["run_dir"] = str(run_dir(job, record["run"]))
    return with_attention(job, review_state(job, records_of_job))


def _occupancy_dir(job):
    return generation.meta(job) / "occupancy"


def occupancy(job, observe=None, *, prune=True):
    """当前有效的占用登记。仅在独占锁内清理；共享锁下传 prune=False。"""
    d = _occupancy_dir(job)
    held = []
    for p in sorted(d.glob("*.json")) if d.exists() else []:
        entry = store.read(p)
        run = load({**job, "job": entry["job"]}, entry["run"])
        if observe and run:
            observed_status(observe, entry["host"], run)
        if run and run["status"] in HOLDING:
            held.append(entry)
        elif observe is None and prune:
            p.unlink()
    return held


def lineage(job, run):
    """从当前节点到 r1（不含 r1），记录里的 parent 在创建时确定。"""
    while run != "r1":
        node = load(job, run)
        if node is None:
            raise Refused(f"找不到 Run {run}。")
        yield node
        run = node["parent"]


def require_child(ctx, job, run):
    record = load(job, run)
    if record is None:
        raise Refused(f"Job {job['job']} 里没有 Run {run}。")
    if not ctx.is_user and (ctx.job != job["job"] or ctx.run != record["parent"]):
        raise Refused("只能控制自己直接委派的 Delegated Run。")


def require_open(job, run):
    for node in lineage(job, run):
        if node.get("closing") or node["status"] == "closed":
            raise Refused(f"Run {node['run']} 已经关闭或正在关闭。需要新任务时用 spawn。")


def require_parent(job, parent):
    records.require_active(job)
    require_open(job, parent)
    if parent != "r1" and load(job, parent)["status"] != "running":
        raise Refused(f"父 Run {parent} 不是 running，请先由它的上级 send 让它继续。")


def _require_free(job, parent, access, own=None):
    for entry in occupancy(job):
        if entry["job"] != job["job"]:
            continue
        for node in lineage(job, entry["run"]):
            if node["parent"] == parent and node["run"] != own:
                if access == "write" or node["access"] == "write":
                    raise Refused(f"这个分支正被占用：{entry['run']}。等它回报或先 close。")


def _acquire(job, run, access):
    """写下占用登记。调用者已经用 _require_free 检查过，并且把 Run 的状态存成了 running。"""
    store.write(_occupancy_dir(job) / f"{job['job']}-{run}.json", {
        "job": job["job"], "run": run, "host": job["host"], "access": access,
        "run_dir": str(meta_run(job, run)), "since": time.time(),
    })


def require_clean(snap, action):
    """委派写之前：已跟踪文件的未提交修改或暂存内容会和 Delegated Run 的提交混在一起，拒绝。"""
    if not snap["dirty"]:
        return
    lines = [
        f"  {repo}：{'、'.join(files[:5])}{' 等' if len(files) > 5 else ''}"
        for repo, files in sorted(snap["dirty"].items())
    ]
    raise Refused(
        f"{action}之前工作区必须干净，这些仓有已跟踪文件的未提交修改或暂存内容：\n"
        + "\n".join(lines) + "\n先提交或 stash，再重试。"
    )


def _round(root, access, number, ticket):
    """一轮开始时的记录：票据和各仓此刻的状态。写的 Run 先过干净检查。"""
    snap = repos.snapshot(root)
    if access == "write":
        require_clean(snap, "委派写入")
    return {"round": number, "started": time.time(), "ticket": ticket, **snap}


def spawn(ctx, job, *, role, workdir, ticket, label=None, over_limit=False, harness=None, account=None):
    parent = ctx.run
    caller = job if ctx.is_main else load(job, parent)
    allowed = (caller or {}).get("delegates", [])
    if role not in allowed:
        raise Refused(f"这个 Run 不能委派 Role {role}。可委派的：{'、'.join(allowed) or '无'}")
    root = Path(job["root"])
    workdir = Path(workdir).resolve()
    if workdir != root and root not in workdir.parents:
        raise Refused(f"Workdir {workdir} 不在 Root {root} 之内。")
    if not ctx.in_rex:
        raise Refused("spawn 需要在 Rex 里运行：Delegated Run 要开在 Rex 的标签页里。")

    # 账号决定 harness；都不给时和 Main Run 用同一个 harness 的默认登录（不继承 Main Run 的账号）。
    catalog = ctx.catalog
    named = accounts.entry(catalog, account) if account else None
    if named and harness and harness != named["harness"]:
        raise Refused(f"账号 {account} 属于 {named['harness']}，不能和 --harness {harness} 一起用。")
    harness, entry = launch.harness_entry(
        catalog, named["harness"] if named else harness or job["harness"])
    spec = launch.role_entry(entry, role)
    access = spec["access"]
    acct = accounts.check(catalog, account, access=access)
    if spec["delegates"]:
        if not entry.get("nested_delegation"):
            raise Refused(f"harness {harness} 不支持 Delegated Run 再委派，不能承载 Role {role}。")
        if acct and not acct.get("nested_delegation", True):
            raise Refused(f"账号 {account} 的运行环境不支持再委派，不能承载 Role {role}。")
    accounts.environment(ctx, account, acct)  # 账号不可用就不委派
    # 激活失败就不委派；前缀在 enter 里重新取
    devenv, _ = launch.activation(ctx, workdir, elsewhere=_elsewhere(acct))

    with generation.locked(job):
        require_parent(job, parent)
        depth = 1 + sum(1 for _ in lineage(job, parent))
        if depth > catalog.get("limits", {}).get("depth", 3):
            raise Refused("达到委派深度硬上限，不能通过 --over-limit 越过。")
        m = records.manifest(job)
        live = sum(r["status"] not in ENDED for r in all_of(job))
        over = guards.check(ctx, m, live=live, over_limit=over_limit)
        _require_free(job, parent, access)
        first = _round(root, access, 1, ticket)

        run = f"r{m.get('next_run', 2)}"
        m["next_run"] = int(run[1:]) + 1
        guards.count(m)
        store.write(records.manifest_path(job), m)

        rdir = run_dir(job, run)
        rdir.mkdir()
        meta_run(job, run).mkdir()
        session = launch.new_session(entry)
        record = {
            "parent": parent, "delegates": spec["delegates"], "opening": True,
            "run": run, "job": job["job"], "role": role, "access": access,
            "harness": harness, "account": account,
            "status": "running", "round": 1, "workdir": str(workdir), "session": session,
            "ticket": ticket, "started": first["started"], "devenv": devenv,
            "rounds": [first], "reports": [],
            # 第一次进入 pane 时交给 harness 的初始输入；launched 之后再进入就是接回
            "publication": uuid.uuid4().hex, "launched": False,
            "prompt": (
                f"你是 Job {job['job']} 的 Delegated Run {run}，Role 是 {role}。\n"
                f"Root：{root}\nWorkdir：{workdir}\n本 Run 的目录：{rdir}\n"
                + ("注意：工作区有未提交的修改，这次看到的是未提交状态，回报里请写明。\n"
                   if first["dirty"] else "")
                + (f"{acct['note']}\n" if acct and acct.get("note") else "")
                + f"\n{REPORT_PROTOCOL}\n\n票据：\n{ticket}"
            ),
        }
        save(job, record)
        _acquire(job, run, access)

    # 标签页里跑的就是恢复命令：第一次启动和 Rex 重启后的接回走同一个入口（enter），
    # 启动命令在那一刻按当时的 generation 拼出来。
    cwd = rdir if spec["cwd"] == "run_dir" else workdir
    title = f"{role}·{label or ticket.splitlines()[0][:24]}"
    try:
        window, block = rex.new_window(
            title, caller_block=ctx.environ["REX_BLOCK"], cwd=cwd,
            argv=[*restore.ENTRY, f"{job['job']}/{run}"],
        )
    except Refused as e:
        # 记录和占用登记已经写下而标签页没开出来：没有 pane 也没有进程，对账永远看不出它已经不在。
        with generation.locked(job):
            record = load(job, run)
            record.update(status="exited", opening=False)
            save(job, record)
            records.journal(job, "run-exited", run=run, reason="标签页没有开出来")
            occupancy(job)
        raise Refused(f"{e}\n这次委派记为 {run}（exited），占用登记已释放；排除原因后重新 spawn。")
    registered = False
    try:
        with generation.locked(job):
            record = load(job, run)
            record.update(opening=False, window=window, block=block)
            save(job, record)
            registered = True
            try:
                require_open(job, run)
                require_parent(job, parent)
            except Refused:
                close_branch(job, subtree(job, run))
                occupancy(job)
                raise
    except (Refused, FileNotFoundError):
        if not registered:
            rex.close_window(window)
        raise
    records.journal(job, "run-spawned", run=run, role=role, access=access)
    if over:
        records.journal(job, "over-limit", run=run, action="spawn", guards=over)
    return record


def enter(ctx, job, run):
    """当前进程即将成为这个 Run 的 harness：第一次是启动，之后是接回（Rex 重启后自动执行，或用户手动）。
    返回（记录，启动命令，启动目录，账号带来的环境变量）。

    接回后的状态：回报过的（done / failed / blocked）不变，对话回来了就还能 send；没回报的记为
    interrupted 并保留占用登记，由 Main Run 决定 send 继续还是 close。对账时已经被记成 exited 的
    （Main Run 先于它被接回）同样改记 interrupted，占用登记重新取，取不到就拒绝。
    """
    root = Path(job["root"])
    catalog = ctx.catalog
    with generation.locked(job):
        record = load(job, run)
        if record is None:
            raise Refused(f"Job {job['job']} 里没有 Run {run}。")
        if record["status"] == "closed":
            raise Refused(f"Run {run} 已经 close，不能接回。需要继续时用 spawn 开一个新的 Run。")
        require_open(job, run)
        state = records.status(job)
        if state == "stopped":
            records.require_active(job)
        before = record["status"]
        if state == "paused" and (before in HOLDING or before == "exited"):
            raise Refused(f"Job {job['job']} 已暂停，先执行 infra agent unpause {job['job']}，"
                          f"再执行 infra agent resume {job['job']}/{run}。")
        session = session_of(job, record)
        first = not record.get("launched") or not session  # 会话还没建立就中断了：重新开始
        if record.get("launched") and alive(record):
            raise Refused(f"Run {run} 的进程还在运行（pane {record.get('block')}），不能启动第二份。")
        _, entry = launch.harness_entry(catalog, record.get("harness") or job["harness"])
        spec = launch.role_entry(entry, record["role"])
        name = record.get("account")
        acct = accounts.check(catalog, name, access=record["access"])
        env = accounts.environment(ctx, name, acct)
        record["devenv"], wrap = launch.activation(ctx, record["workdir"], elsewhere=_elsewhere(acct))
        if (first and before == "running") or before == "exited":
            require_parent(job, record["parent"])
        if before == "exited":
            _require_free(job, record["parent"], record["access"], run)
            record["status"] = "running" if first else "interrupted"
        elif not first and before in ("running", "interrupted"):
            record["status"] = "interrupted"
        rdir = run_dir(job, run)
        cwd = rdir if spec["cwd"] == "run_dir" else Path(record["workdir"])
        argv = wrap + launch.executable(ctx, record, acct, cwd, launch.command(
            entry, record["role"], session=session, resume=not first,
            prompt=record["prompt"] if first else None,
            root=str(root), workdir=record["workdir"], run_dir=str(rdir)))
        record["launched"] = True
        record["proc"] = jobs.this_process(ctx)
        if ctx.environ.get("REX_BLOCK"):
            record["block"] = ctx.environ["REX_BLOCK"]
            record["window"] = rex.window_of(record["block"]) or record.get("window")
        save(job, record)
        if before == "exited":
            _acquire(job, run, record["access"])
        set_attention(job, run, None)
        records.journal(job, "run-started" if first else "run-resumed", run=run,
                        status=record["status"])
    return record, argv, cwd, env


def _elsewhere(acct):
    return bool(acct and acct.get("launcher"))


def send(ctx, job, run, message, over_limit=False):
    """把指令发给一个已经回报过的 Run。对 done / failed 是新的一轮：重新取占用登记、重新做干净检查
    和 HEAD 记录，轮次加一。对 blocked / interrupted 是答复，仍在原来那一轮、占用登记一直持有。
    两种情况它都回到 running，必须再次 report。"""
    require_child(ctx, job, run)
    reconcile(ctx, job)
    root = job["root"]
    with generation.locked(job):
        records.require_active(job)
        record = load(job, run)
        if record is None:
            raise Refused(f"Job {job['job']} 里没有 Run {run}。")
        require_open(job, run)
        require_parent(job, record["parent"])
        before = record["status"]
        if before == "running":
            raise Refused(
                f"Run {run} 还在 running，不接受 send。等它回报；它停在权限确认框上时，"
                "由用户到它的标签页里回答。"
            )
        if before in ENDED or not alive(record):
            raise Refused(
                f"Run {run} 的进程已经不在（{before}），对话续不上。用 spawn 开一个新的 Run，"
                "票据里写明上一轮的结论在哪个证据文件。"
            )
        over, new_round = [], before in ("done", "failed")
        if new_round:
            m = records.manifest(job)
            over = guards.check(ctx, m, round=record["round"], over_limit=over_limit)
            _require_free(job, record["parent"], record["access"], run)
            record["rounds"].append(_round(root, record["access"], record["round"] + 1, message))
            guards.count(m)
            store.write(records.manifest_path(job), m)
            record["round"] += 1
        record["status"] = "running"
        record["publication"] = uuid.uuid4().hex
        save(job, record)
        set_attention(job, run, None)
        if new_round:
            _acquire(job, run, record["access"])

        head = (f"委派者发来第 {record['round']} 轮的指令" if new_round else "委派者的答复")
        try:
            rex.send(record["block"], f"{head}，做完后再次执行 infra agent report：\n\n{message}")
        except Refused:
            latest = load(job, run)
            if latest["status"] == "running" and latest["publication"] == record["publication"]:
                if new_round:
                    record["rounds"].pop()
                    record["round"] -= 1
                record["status"] = before
                save(job, record)
                occupancy(job)
            raise
    records.journal(job, "run-sent", run=run, round=record["round"], new_round=new_round)
    if over:
        records.journal(job, "over-limit", run=run, action="send", guards=over)
    return record


def report(job, run, verdict, body):
    """Delegated Run 回报这一轮的结果。只写它自己的 Run 目录（见本文件开头）。"""
    record = load(job, run)
    if record and record["delegates"]:
        # 共享锁挡住 spawn/send/close；回报只读占用登记，只向自己的 Run 目录发布。
        with generation.locked(job, shared=True):
            require_open(job, run)
            if verdict != "blocked":
                for child in occupancy(job, prune=False):
                    if child["job"] != job["job"] or child["run"] == run:
                        continue
                    if any(n["run"] == run for n in lineage(job, child["run"])):
                        raise Refused(f"子 Run {child['run']} 仍持有占用登记。")
            return _publish_report(job, run, verdict, body)
    return _publish_report(job, run, verdict, body)


def _publish_report(job, run, verdict, body):
    root, job_id = job["root"], job["job"]
    rdir = run_dir(job, run)
    record = load(job, run)
    if record is None:
        raise Refused(f"找不到 Run {job_id}/{run} 的记录：{rdir}")
    if record.get("closing"):
        raise Refused(f"Run {run} 正在关闭。")
    if record["status"] != "running":
        raise Refused(
            f"Run {run} 当前是 {record['status']}，不在 running，不能回报。"
            "如果 Main Run 发来了新的指令，新一轮开始后再回报。"
        )
    receipt = uuid.uuid4().hex
    evidence = rdir / f"report-{record['round']}-{receipt}.md"
    evidence.write_text(body)
    entry = {
        "id": receipt, "generation": job["generation"], "job": job_id, "run": run,
        "round": record["round"], "verdict": verdict,
        "evidence": str(evidence), "time": time.time(),
    }
    if record["access"] == "write":
        # 实际改动以这里的对比为准，回报正文只是补充
        now = repos.snapshot(root)
        entry["snapshot"] = now
        entry["changes"] = {
            "repos": repos.moved(record["rounds"][-1]["heads"], now["heads"]),
            "uncommitted": sorted(now["dirty"]),
        }
    generation.check(job)
    if not store.publish(rdir / f"report-{record['publication']}.json", entry):
        evidence.unlink()
        raise Refused("这一轮已经回报。")
    return record


def overlay(job, record):
    if record and not record.get("closing") and record["status"] == "running":
        path = run_dir(job, record["run"]) / f"report-{record['publication']}.json"
        entry = store.read(path)
        if entry and (entry["generation"], entry["job"], entry["run"], entry["round"]) == (
                job["generation"], job["job"], record["run"], record["round"]):
            record["status"] = entry["verdict"]
            record["reports"].append(entry)
    return record


def reconcile(ctx, job, *, restoring=False):
    """沙箱之外的动作在读记录前先对账：进程消失而没有回报的 Run 记为 exited，
    只读 Run 自己写下的回报补记进 journal，失效的占用登记清掉。"""
    if job["host"] != ctx.host or ctx.environ.get("INFRA_AGENT_ELSEWHERE"):
        raise Refused(f"只能在归属主机 {job['host']} 上对账。")
    if not records.manifest_path(job).exists():
        return
    with generation.locked(job):
        m = records.manifest(job)
        seen = m.setdefault("journaled_reports", {})
        for record in all_of(job):
            run = record["run"]
            if not record.get("closing") and record["status"] == "running" and (record.get("block") or record.get("proc")):
                if not alive(record):
                    if restoring and record.get("block") and rex.pane_state(record["block"]) == "alive":
                        # Rex 正在原 pane 里逐层恢复，保留尚未确认退出的原占用。
                        continue
                    record = load(job, run)  # 可能刚好在这一刻回报了
                    if record["status"] == "running":
                        record["status"] = "exited"
                        save(job, record)
                        records.journal(job, "run-exited", run=run)
            if len(record["reports"]) > seen.get(run, 0):
                save(job, record)
            for report in record["reports"][seen.get(run, 0):]:
                records.journal(job, "run-reported", run=run,
                                verdict=report["verdict"], round=report["round"])
            seen[run] = len(record["reports"])
        store.write(records.manifest_path(job), m)
        occupancy(job)


def wait(ctx, job, run_ids, timeout=None):
    """阻塞到任一指定的 Run 离开 running、或者停下来等用户（attention），或超时。
    返回值只是提示，以 show 的记录为准。同一次 attention 只提示一次，再 wait 就继续等它的结果。"""
    for run in run_ids:
        require_child(ctx, job, run)
    poll = float(ctx.environ.get("INFRA_AGENT_POLL", "2"))
    deadline = None if timeout is None else time.monotonic() + timeout
    # 有的 harness 在请求批准的那一刻就触发 hook，随后可能由自动审查放行：等它持续一段时间再算数。
    harnesses = ctx.catalog["harnesses"]
    grace = lambda r: harnesses.get(r.get("harness") or job["harness"], {}).get("attention_grace", 0)
    while True:
        reconcile(ctx, job)
        changed = [
            {"run": r["run"], "status": r["status"]}
            for r in all_of(job) if r["run"] in run_ids and r["status"] != "running"
        ]
        waiting = []
        for r in all_of(job):
            found = attention(job, r) if ctx.is_main else None
            if found and time.time() - found["since"] >= grace(r):
                path = run_dir(job, "r1") / f"attention-{r['run']}-{found['since']}.json"
                if store.publish(path, found):
                    waiting.append({"run": r["run"], **found})
        if changed or waiting:
            return {"changed": changed, "attention": waiting, "timeout": False}
        if deadline is not None and time.monotonic() >= deadline:
            return {"changed": [], "attention": [], "timeout": True}
        time.sleep(poll)


def review_state(job, records_of_job):
    """给只读的 Run 标出它审的是不是未提交状态、是否已过期。只用于显示，不写回记录。

    过期：这一轮开始之后，该 Root 又有写的 Run 开始过一轮（不分 Job），或者某个仓的 HEAD 已经变了
    （Main Run 自己的提交不经过占用登记，只能从 HEAD 看出来）。
    """
    root = job["root"]
    now = None
    writers = []
    for p in (generation.meta(job) / "jobs").glob("*/runs/*/run.json"):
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
        record["review"] = review_snapshot(base, now)
        record["review"]["stale"][:0] = stale
    return records_of_job


def review_snapshot(base, now, overlap=False):
    stale = [
        f"{c['repo']} 的 HEAD 已从 {repos.short(c['from'])} 变为 {repos.short(c['to'])}"
        for c in repos.moved(base["heads"], now)
    ]
    return {"uncommitted": bool(base["dirty"]), "write_overlap": overlap, "stale": stale}


def holding(job):
    return [r for r in all_of(job) if r["status"] in HOLDING]


def subtree(job, run):
    for node in all_of(job):
        if node["status"] != "closed" and any(n["run"] == run for n in lineage(job, node["run"])):
            yield node


def close(ctx, job, run_ids, force=False):
    """关闭 Delegated Run 的 pane。关闭后它的对话上下文不能再续上。"""
    for run in run_ids:
        require_child(ctx, job, run)
    reconcile(ctx, job)
    with generation.locked(job):
        targets = {}
        for run in run_ids:
            for node in subtree(job, run):
                if not force and (node["status"] == "running" or
                                  (node["run"] != run and node["status"] != "exited")):
                    raise Refused(f"Run {node['run']}（{node['status']}）仍在，使用 --force 关闭。")
                targets[node["run"]] = node
        close_branch(job, targets.values())
        occupancy(job)


def close_branch(job, nodes, *, stopping=False):
    nodes = list(nodes)
    for node in nodes:
        node["closing"] = True
        save(job, node)
    # 编号单调递增，子 Run 总在其父 Run 之后创建。
    for node in sorted(nodes, key=lambda r: int(r["run"][1:]), reverse=True):
        status = "exited" if stopping and node["status"] in HOLDING else "closed"
        end(job, node, status)


def end(job, record, status):
    if record["status"] == "closed":
        return
    # TODO: 这里关的是整个标签页。支持分屏之后要改成只关这个 Run 的 pane，否则会连同父 Run 一起关掉。
    if record.get("opening") and not record.get("window"):
        raise Refused(f"Run {record['run']} 的标签页还在创建，稍后重试。")
    if record.get("window"):
        try:
            rex.close_window(record["window"])
        except Refused:
            if not record.get("block") or rex.pane_state(record["block"]) != "gone":
                raise
    record["status"] = status
    save(job, record)
    records.journal(job, f"run-{status}", run=record["run"])


def unlock_preview(job):
    d = _occupancy_dir(job)
    return [store.read(p) for p in sorted(d.glob("*.json"))] if d.exists() else []


def unlock(job):
    """强制清除这个 Root 的占用登记。"""
    with generation.locked(job):
        for p in _occupancy_dir(job).glob("*.json"):
            p.unlink()
