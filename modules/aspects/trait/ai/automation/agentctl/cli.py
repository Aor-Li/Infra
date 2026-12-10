"""infra agent 的各个动作。每次调用是一个短命进程。"""
import argparse
import json
import os
import sys
import uuid

from . import jobs, launch, records, runs, store, tasks
from . import records as records_mod
from .context import Context, Refused


def cmd_run(ctx, args):
    harness, entry = launch.harness_entry(ctx.catalog, args.harness)
    role = None if args.bare else args.role
    spec = launch.role_entry(entry, role)
    outer = jobs.find_root(ctx.cwd.parent)
    if outer:
        print(f"提示：{ctx.cwd} 处在另一个 Root 之内（{outer}）。在这里登记 Task 或委派会被拒绝，"
              f"要做任务请到 {outer} 启动。", file=sys.stderr)
    session = str(uuid.uuid4())
    job = jobs.create(
        ctx, root=ctx.cwd, harness=harness, role=role,
        delegates=spec["delegates"], session=session,
    )
    exec_main(ctx, entry, job)


def exec_main(ctx, entry, job, resume=False):
    """在当前 pane 里把进程换成 harness。之后这个进程就是 Main Run。"""
    root = job["root"]
    argv = launch.command(entry, job["role"], session=job["session"], resume=resume,
                          root=root, workdir=root)
    env = {
        **ctx.environ,
        "INFRA_AGENT_JOB": job["job"],
        "INFRA_AGENT_RUN": "r1",
        "INFRA_AGENT_ROOT": root,
    }
    jobs.mark_main(ctx, job)
    sys.stdout.flush()
    os.chdir(root)
    os.execvpe(argv[0], argv, env)


def cmd_resume(ctx, args):
    user_only(ctx, "resume")
    if args.target:
        job, run = resolve(ctx, args.target)
    else:
        root = str(jobs.find_root(ctx.cwd) or ctx.cwd)
        lost = [j for j in jobs.all_local(ctx)
                if j["root"] == root and j["status"] == "active" and not jobs.main_alive(j)]
        if len(lost) != 1:
            raise Refused("这个 Root 下没有唯一一个丢失了 Main Run 的 Job，请给出编号。用 infra agent list 查看。")
        job, run = lost[0], None
    owned(ctx, job, "resume")
    if run not in (None, "r1"):
        raise Refused("目前只能接回 Main Run；Delegated Run 的接回尚未实现。")
    if job["status"] == "stopped":
        raise Refused(f"Job {job['job']} 已停止，不能接回。记录仍在，可以用 show 查看。")
    if jobs.main_alive(job):
        raise Refused(f"Job {job['job']} 的 Main Run 还在运行（pid {job['main']['pid']}），不能启动第二份。")
    _, entry = launch.harness_entry(ctx.catalog, job["harness"])
    exec_main(ctx, entry, job, resume=True)


def cmd_close(ctx, args):
    not_from_delegated(ctx, "close")
    by_job = {}
    for target in args.runs:
        job, run = resolve(ctx, target)
        by_job.setdefault(job["job"], (job, []))[1].append(run)
    for job, run_ids in by_job.values():
        owned(ctx, job, "close")
        runs.close(ctx, job, run_ids, force=args.force)
    print("已关闭：" + "、".join(args.runs))


def cmd_stop(ctx, args):
    user_only(ctx, "stop")
    job, _ = resolve(ctx, args.job)
    owned(ctx, job, "stop")
    runs.reconcile(ctx, job)
    busy = runs.holding(job)
    if busy and not args.force:
        who = "、".join(f"{r['run']}（{r['role']}，{r['status']}）" for r in busy)
        raise Refused(f"还有没结束的 Delegated Run：{who}。等它们回报，或加 --force 终止它们。")
    for record in runs.all_of(job):
        runs.end(job, record, "exited" if record["status"] in runs.HOLDING else "closed")
    if records.agent_dir(job["root"]).is_dir():
        with store.locked(records.agent_dir(job["root"])):
            runs.occupancy(job["root"])
            tasks.release(job)
        records.journal(job, "job-stopped")
    job["status"] = "stopped"
    jobs.save(ctx, job)
    print(f"Job {job['job']} 已停止。记录保留在 {records.job_dir(job)}")


def cmd_unlock(ctx, args):
    user_only(ctx, "unlock")
    root = jobs.find_root(ctx.cwd)
    if root is None:
        raise Refused(f"{ctx.cwd} 不在任何 Root 之内，没有可清除的登记。")
    cleared = runs.unlock_preview(root)
    task = store.read(tasks.lock_path(root))
    print(f"Root：{root}")
    if task:
        print(f"  Task 锁：{task['playbook']}（Job {task['job']}，主机 {task['host']}）")
    for o in cleared:
        print(f"  占用登记：{o['job']}/{o['run']}（{o['access']}，主机 {o['host']}）")
    if not task and not cleared:
        print("  没有登记。")
        return
    print("清除后，别的 Run 可以在仍有 agent 工作的 Root 上启动。输入 yes 确认：", end="", flush=True)
    if sys.stdin.readline().strip() != "yes":
        raise Refused("没有确认，什么都没有改动。")
    runs.unlock(root)
    print("已清除。")


def cmd_list(ctx, args):
    records = jobs.all_local(ctx)
    root = jobs.find_root(ctx.cwd)
    if root:  # 当前 Root 下由别的主机启动的 Job
        known = {r["job"] for r in records}
        for d in sorted(records_mod.agent_dir(root).iterdir()):
            other = jobs.from_root(root, d.name) if d.is_dir() and d.name not in known else None
            if other:
                records.append(other)
    if args.json:
        print(json.dumps(records, ensure_ascii=False, indent=1))
        return
    for r in records:
        print(f"{r['job']}  {r['status']:8}  {r['role'] or '-':13}  {r['host']}  {r['root']}")


def caller_job(ctx):
    """受管 Run 调用时，它所属的 Job。"""
    job = jobs.load(ctx, ctx.job) if ctx.job else None
    if job is None:
        raise Refused("这个动作只能在受管的 Run 里调用（先用 infra agent run 启动）")
    return job


def resolve(ctx, target=None):
    """把 `j1`、`r2`、`j1/r2` 或空解析成（Job，Run 编号或 None）。"""
    job_id, run = None, None
    for part in (target or "").split("/"):
        if part.startswith("r") and part[1:].isdigit():
            run = part
        elif part:
            job_id = part
    job_id = job_id or ctx.job
    root = jobs.find_root(ctx.cwd)
    if job_id:
        job = jobs.load(ctx, job_id) or (root and jobs.from_root(root, job_id))
        if not job:
            raise Refused(f"找不到 Job {job_id}。用 infra agent list 查看可用的编号。")
        return job, run
    here = [j for j in jobs.all_local(ctx)
            if j["status"] == "active" and j["root"] == str(root or ctx.cwd)]
    if len(here) != 1:
        raise Refused("这里不能确定是哪个 Job，请给出编号。用 infra agent list 查看。")
    return here[0], run


def owned(ctx, job, action):
    if job["host"] != ctx.host:
        raise Refused(
            f"Job {job['job']} 归属主机 {job['host']}，{action} 只能在那台机器上执行。"
            "在这里可以用 list 和 show 查看。"
        )


def user_only(ctx, action):
    if not ctx.is_user:
        raise Refused(f"{action} 只能由用户执行，受管的 Run 不能调用。需要时请告诉用户。")


def not_from_delegated(ctx, action):
    if ctx.is_delegated:
        raise Refused(f"Delegated Run 不能调用 {action}。它只负责自己的工作并用 report 回报。")


def emit(args, data, text):
    print(json.dumps(data, ensure_ascii=False, indent=1) if args.json else text)


def delegating_job(ctx):
    """调用者必须是有委派权的 Main Run。"""
    job = caller_job(ctx)
    if not ctx.is_main or not job["delegates"]:
        raise Refused("这个 Run 没有委派权：只有带委派权的 Main Run 能调用这个动作。")
    if job["status"] == "stopped":
        raise Refused(f"Job {job['job']} 已停止，不能再登记 Task 或委派。请用户重新执行 infra agent run。")
    owned(ctx, job, "这个动作")
    return job


def cmd_begin(ctx, args):
    tasks.begin(ctx, delegating_job(ctx), args.playbook)
    print(f"已登记 Task：{args.playbook}")


def cmd_finish(ctx, args):
    job = delegating_job(ctx)
    runs.reconcile(ctx, job)
    busy = runs.holding(job)
    if busy:
        who = "、".join(f"{r['run']}（{r['status']}）" for r in busy)
        raise Refused(f"还有持有占用登记的 Delegated Run：{who}。等它们回报，或先 close。")
    task = tasks.finish(ctx, job, abandon=args.abandon)
    print(f"Task {task['playbook']} 已结束：{task['status']}")


def cmd_spawn(ctx, args):
    if ctx.is_delegated:
        raise Refused("Delegated Run 不能再委派：委派只有一层。需要帮手时用 harness 内置的子 agent。")
    job = delegating_job(ctx)
    runs.reconcile(ctx, job)
    run = runs.spawn(ctx, job, role=args.role, workdir=args.workdir or ctx.cwd,
                     ticket=args.ticket, label=args.label)
    print(run["run"])


def cmd_report(ctx, args):
    if not ctx.is_delegated:
        raise Refused("report 只能由 Delegated Run 调用，用来回报它这一轮的结果。")
    run = runs.report(ctx.root, ctx.job, ctx.run, args.verdict, sys.stdin.read())
    print(f"已回报：{run['run']} {args.verdict}")


def cmd_wait(ctx, args):
    not_from_delegated(ctx, "wait")
    job, _ = resolve(ctx)
    result = runs.wait(ctx, job, args.runs, timeout=args.timeout)
    lines = [f"{c['run']} {c['status']}" for c in result["changed"]] or ["超时，没有 Run 发生变化"]
    emit(args, result, "\n".join(lines) + "\n用 infra agent show <run 编号> 核对记录。")


def cmd_show(ctx, args):
    job, run = resolve(ctx, args.target)
    runs.reconcile(ctx, job)
    if run:
        view = runs.load(job, run)
        if view is None:
            raise Refused(f"Job {job['job']} 里没有 Run {run}。")
    else:
        view = {**job, "task": tasks.current(job), "runs": runs.all_of(job), "occupancy": []}
        if records.agent_dir(job["root"]).is_dir():
            with store.locked(records.agent_dir(job["root"])):
                view["occupancy"] = runs.occupancy(job["root"])
    emit(args, view, render_run(view) if run else render_job(view))


def render_run(r):
    lines = [f"{r['run']}  {r['role']}（{r['access']}）  {r['status']}  第 {r['round']} 轮",
             f"  Workdir：{r['workdir']}",
             f"  pane：{r.get('block', '无')}",
             f"  票据：{r['ticket'].splitlines()[0]}"]
    for rep in r["reports"]:
        lines.append(f"  第 {rep['round']} 轮回报 {rep['verdict']}：{rep['evidence']}")
    return "\n".join(lines)


def render_job(v):
    task = v["task"]
    lines = [
        f"Job {v['job']}  {v['status']}  Role {v['role'] or '无'}  主机 {v['host']}",
        f"  Root：{v['root']}",
        f"  记录目录：{records.job_dir(v)}",
        f"  Task：{task['playbook']}（{task['status']}）" if task else "  Task：无",
    ]
    held = "、".join(f"{o['job']}/{o['run']}（{o['access']}）" for o in v["occupancy"])
    lines.append(f"  占用登记：{held or '无'}")
    lines += [render_run(r) for r in v["runs"]] or ["没有 Delegated Run。"]
    return "\n".join(lines)


def parser():
    p = argparse.ArgumentParser(prog="infra agent")
    sub = p.add_subparsers(dest="action", required=True)

    s = sub.add_parser("run", help="启动一段对话（Main Run）")
    s.add_argument("--role", default="orchestrator")
    s.add_argument("--bare", action="store_true", help="不带 Role 的原生对话")
    s.add_argument("--harness")
    s.set_defaults(fn=cmd_run)

    s = sub.add_parser("resume", help="把丢失的 Main Run 接回来")
    s.add_argument("target", nargs="?")
    s.set_defaults(fn=cmd_resume)

    s = sub.add_parser("close", help="关闭 Delegated Run 的 pane")
    s.add_argument("runs", nargs="+", metavar="RUN")
    s.add_argument("--force", action="store_true", help="终止还在 running 的 Run")
    s.set_defaults(fn=cmd_close)

    s = sub.add_parser("stop", help="结束一个 Job")
    s.add_argument("job")
    s.add_argument("--force", action="store_true", help="终止还没结束的 Delegated Run")
    s.set_defaults(fn=cmd_stop)

    s = sub.add_parser("unlock", help="强制清除当前 Root 的占用登记和 Task 锁（只限用户）")
    s.set_defaults(fn=cmd_unlock)

    s = sub.add_parser("list", help="列出 Job")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_list)

    s = sub.add_parser("begin", help="登记一个 Task（由 Playbook 调用）")
    s.add_argument("playbook")
    s.set_defaults(fn=cmd_begin)

    s = sub.add_parser("finish", help="结束当前 Task")
    s.add_argument("--abandon", action="store_true", help="放弃而不是完成")
    s.set_defaults(fn=cmd_finish)

    s = sub.add_parser("spawn", help="委派一个 Delegated Run")
    s.add_argument("--role", required=True)
    s.add_argument("--workdir")
    s.add_argument("--label", help="标签页名字里 Role 之后的部分，默认取票据的开头")
    s.add_argument("ticket", help="交给它的票据或说明")
    s.set_defaults(fn=cmd_spawn)

    s = sub.add_parser("report", help="回报这一轮的结果，正文从标准输入读取")
    s.add_argument("verdict", choices=["done", "failed", "blocked"])
    s.set_defaults(fn=cmd_report)

    s = sub.add_parser("wait", help="等待 Delegated Run 的状态变化")
    s.add_argument("runs", nargs="+", metavar="RUN")
    s.add_argument("--timeout", type=float, help="最多等待的秒数")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_wait)

    s = sub.add_parser("show", help="查看一个 Job 或 Run 的记录")
    s.add_argument("target", nargs="?", help="j1、r2 或 j1/r2；省略时是当前 Job")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_show)
    return p


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        args.fn(Context(), args)
    except Refused as e:
        print(f"拒绝：{e}", file=sys.stderr)
        return 1
    return 0
