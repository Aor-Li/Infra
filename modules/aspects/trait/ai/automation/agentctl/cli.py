"""infra agent 的各个动作。每次调用是一个短命进程。

各动作的规则

resume    只能由用户（或 Rex）执行；进程还活着时拒绝，不启动第二份。接回 Delegated Run 要在 Rex 的 pane 里。
attach    把焦点切到 Run 的 pane：Job 编号是 Main Run，`<run>` 是 Delegated Run。
run       默认以 orchestrator 启动；--role 指定其它 Role；--bare 不带 Role、不注入任何自动化指令；
          --harness、--account 见 ../automation.nix 的「harness 与账号」。
spawn     --harness、--account 同上。Rex 没能开出标签页时，这个 Run 记为 exited 并释放占用登记。
accounts  列出 harness 和具名账号，以及各账号在本机是否可用。谁都可以调用。
login     只能由用户执行：在账号目录里运行 harness 的登录命令，只对「登录」形态的账号有意义。
stop      有 running / blocked / interrupted 的 Delegated Run 时默认拒绝并列出，--force 才终止（记为
          exited）；然后关子 Run 的 pane、释放占用登记和写 Job 名额。Main Run 的对话和记录保留。
pause / unpause  用户或同 Job 的 Main Run 变更 Job 状态，见 records.py。
unlock    用户可在任意主机预览并确认清除当前代的占用登记；Job 本身的状态保留。
reset     用户确认后替换整代 current；旧材料可由 run --continue-from <旧 Job> 接续，见 generation.py。
report    Run 不处于 running 时拒绝。写的 Run 回报时程序记录各仓 HEAD 的变化和未提交的修改。
send      正文经 Rex 作为一次输入提交给对方的 pane。Main Run 和用户都可以调用。
close     对 running 的 Run 需要 --force。
"""
import argparse
from contextlib import nullcontext
import json
import os
import re
import sys
import unicodedata
from pathlib import Path

from . import accounts, generation, jobs, launch, records, repos, restore, rex, roots, runs, store
from .context import Context, Refused


def cmd_run(ctx, args):
    user_only(ctx, "run")
    catalog = ctx.catalog
    named = accounts.entry(catalog, args.account) if args.account else None
    if named and args.harness and args.harness != named["harness"]:
        raise Refused(f"账号 {args.account} 属于 {named['harness']}，不能和 --harness {args.harness} 一起用。")
    harness, entry = launch.harness_entry(catalog, named["harness"] if named else args.harness)
    if args.bare:
        if args.continue_from or args.force:
            raise Refused("--continue-from 和 --force 只适用于带 Role 的 Job。")
        acct = accounts.check(catalog, args.account, access="write", main=True)
        env = {k: v for k, v in ctx.environ.items() if not k.startswith("INFRA_AGENT_")}
        env.update(accounts.environment(ctx, args.account, acct))
        rest = args.rest[1:] if args.rest[:1] == ["--"] else args.rest
        argv = accounts.wrap(acct, [*entry["bare"]["argv"], *rest], ctx.cwd)
        try:
            os.execvpe(argv[0], argv, env)
        except OSError as exc:
            raise Refused(f"无法启动 {harness}：{exc}") from exc
    if args.rest:
        raise Refused("传递原生 harness 参数需要 --bare。")
    role = args.role
    spec = launch.role_entry(entry, role)
    acct = accounts.check(catalog, args.account, access=spec["access"], main=True)
    accounts.environment(ctx, args.account, acct)  # 账号不可用就不登记 Job
    activation = launch.activation(ctx, ctx.cwd, inherited=True)  # 激活失败就不登记 Job
    session = launch.new_session(entry)
    root = repos.worktree_root(ctx.cwd)
    shared = [Path(path).resolve() for path in catalog.get("sharedPaths", [])]
    if any(root.is_relative_to(p) for p in shared) and not any(ctx.state.resolve().is_relative_to(p) for p in shared):
        print("提示：Root 在共享盘上。需要跨节点登记时，请把 ~/.infra 放在共享盘并软链回来。", file=sys.stderr)
    prompt = None
    if args.continue_from:
        if not re.fullmatch(r"j[0-9a-f]+", args.continue_from):
            raise Refused("--continue-from 需要带 Role 的 Run 和旧 Job 编号。")
        old = jobs.locate(ctx, args.continue_from) or jobs.load(ctx, args.continue_from)
        materials = records.job_dir({"root": root, "job": args.continue_from})
        if not materials.is_dir() or (old and (old["root"] != str(root) or generation.status(old)[0] != "obsolete")):
            raise Refused("只能接续这个 Root 下已失效 Job 的任务材料。")
        if jobs.from_root(root, args.continue_from):
            raise Refused("这个 Job 仍在当前一代。")
        prompt = (f"接续旧 Job {args.continue_from}。先读 {materials} 下的 spec.md、issues/、"
                  "runs/ 中的进度、证据与回报。旧进程可能仍在写，需固定内容时先复制。")
    roots.establish(ctx, root)
    token = generation.first(root, ctx.host, force=args.force)
    records._git_exclude(root)
    scope = {"root": root, "generation": token}
    with generation.locked(scope):
        if spec["access"] == "write":
            records.require_slot(scope, ctx.host)
        existing = []
        if spec["access"] == "read":
            existing = [m for m in records.all_in_generation(scope) if m["status"] != "stopped"]
        job = jobs.create(
            ctx, root=root, harness=harness, role=role, delegates=spec["delegates"],
            session=session, account=args.account, token=token, workdir=ctx.cwd,
        )
        records.ensure(job, spec["access"])
        if spec["access"] == "write":
            records.mark_write_overlap(job)
    if spec["access"] == "read" and existing:
        print("这个 Root 已有 Job：" + "、".join(
            f"{m['job']}（{m['role']}，{m['host']}，{m['status']}）" for m in existing))
    if prompt:
        prompt += f" 新产出写入 {runs.run_dir(job, 'r1')}。"
    try:
        exec_main(ctx, entry, job, activation, prompt=prompt)
    except (OSError, Refused) as exc:
        try:
            with generation.locked(job):
                summary = records.manifest(job)
                summary["status"] = "stopped"
                store.write(records.manifest_path(job), summary)
                records.journal(job, "job-start-failed")
        except Refused:
            # 换代已释放这一代的名额。
            pass
        jobs.release(ctx, job)
        raise Refused(f"没能启动 Main Run：{exc}") from exc


def exec_main(ctx, entry, job, activation=None, resume=False, prompt=None):
    """在当前 pane 里启动或接回 Main Run。"""
    root = job["root"]
    workdir = job.get("workdir", root)
    name = job.get("account")
    spec = launch.role_entry(entry, job["role"])
    acct = accounts.check(ctx.catalog, name, access=spec["access"], main=True)
    env = accounts.environment(ctx, name, acct)
    job["devenv"], wrap = activation or launch.activation(ctx, workdir, inherited=ctx.cwd == Path(workdir))
    rdir = runs.run_dir(job, "r1")
    cwd = rdir if spec["cwd"] == "run_dir" else workdir

    with generation.locked(job) if job.get("generation") else nullcontext():
        latest = jobs.load(ctx, job["job"])
        if not latest:
            raise Refused(f"Job {job['job']} 的本机登记已清除。")
        summary = records.manifest(job) if job.get("generation") else latest
        if summary["status"] == "stopped":
            raise Refused(f"Job {job['job']} 已停止，不能接回。记录仍在，可以用 show 查看。")
        if jobs.main_alive(latest):
            raise Refused(f"Job {job['job']} 的 Main Run 还在运行（pid {latest['main']['pid']}），不能启动第二份。")
        if summary.get("access", spec["access"]) != spec["access"]:
            raise Refused(f"Role {job['role']} 的读写级别已变更。请先 stop，再用新配置 run。")
        if summary["status"] == "paused":
            notice = f"Job {job['job']} 仍处于暂停状态。继续工作前执行 infra agent unpause {job['job']}。"
            print(notice, flush=True)
            prompt = f"{notice}\n{prompt}" if prompt else notice
        job["session"] = latest.get("session")
        if resume and not job["session"]:
            raise Refused(f"Job {job['job']} 的会话编号还没有记下（这个 agent 程序在第一条消息之后才回报），"
                          "没有对话可以接回。用 infra agent stop 结束它，再重新 run。")
        job["delegates"] = spec["delegates"]
        prefix = spec.get("commandPrefix", entry.get("commandPrefix", []))
        argv = wrap + launch.executable(ctx, job, acct, cwd, launch.command(
            entry, job["role"], session=job["session"], resume=resume, prompt=prompt,
            root=root, workdir=workdir, run_dir=str(rdir)), prefix)
        job["catalog"] = jobs.hold(ctx, job)
        jobs.mark_main(ctx, job)
    become(ctx, job, "r1", argv, cwd, target=job["job"], env=env)


def become(ctx, job, run, argv, cwd, target, env=None):
    """上报怎样恢复，然后把当前进程换成 harness。env 是账号带来的变量，只进 harness 的环境。"""
    restore.report(ctx, target, cwd)
    sys.stdout.flush()
    os.chdir(cwd)
    os.execvpe(argv[0], argv, {**restore.harness_env(ctx, job, run), **(env or {})})


def enter_delegated(ctx, job, run):
    """在当前 pane 里启动或接回一个 Delegated Run。spawn 开出的标签页里跑的就是这个。"""
    if not ctx.in_rex:
        raise Refused("接回 Delegated Run 需要在 Rex 的 pane 里执行：Main Run 要靠 pane 给它发指令。")
    record, argv, cwd, env = runs.enter(ctx, job, run)
    jobs.hold(ctx, job)
    if record["status"] == "interrupted":
        print(f"Run {run} 已接回，记为 interrupted：等直接委派者用 send 让它继续，或者 close。", flush=True)
    become(ctx, job, run, argv, cwd, target=f"{job['job']}/{run}", env=env)


def cmd_resume(ctx, args):
    user_only(ctx, "resume")
    if args.target:
        job, run = resolve(ctx, args.target)
    else:
        root = str(jobs.find_root(ctx.cwd) or ctx.cwd)
        lost = [j for j in jobs.all_local(ctx)
                if j["host"] == ctx.host and j["root"] == root
                and generation.status(j)[0] in ("current", "bare")
                and records.status(j) in ("active", "paused") and not jobs.main_alive(j)]
        if len(lost) != 1:
            raise Refused("这个 Root 下没有唯一一个丢失了 Main Run 的 Job，请给出编号。用 infra agent list 查看。")
        job, run = lost[0], None
    owned(ctx, job, "resume")
    if not job.get("bare"):
        runs.reconcile(ctx, job, restoring=True)
    if run not in (None, "r1"):
        return enter_delegated(ctx, job, run)
    _, entry = launch.harness_entry(ctx.catalog, job["harness"])
    exec_main(ctx, entry, job, resume=True)


def width(text):
    """终端里占的列数：全角字符占两列。"""
    return sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in text)


def pad(text, to):
    return text + " " * (to - width(text))


def cmd_accounts(ctx, args):
    catalog = ctx.catalog
    view = {"default_harness": catalog["default_harness"], "harnesses": sorted(catalog["harnesses"]),
            "accounts": []}
    for name, acct in sorted(catalog.get("accounts", {}).items()):
        ok, why = accounts.state(ctx, name, acct)
        view["accounts"].append({"account": name, "harness": acct["harness"],
                                 "about": acct.get("about", ""), "usable": ok, "state": why})
    lines = ["agent 程序（不带 --account 时用它日常的登录）"]
    lines += [f"  {h}{'（默认）' if h == view['default_harness'] else ''}" for h in view["harnesses"]]
    lines += ["", "具名账号"]
    rows = [(a["account"], a["harness"], "可用" if a["usable"] else "不可用", a["about"])
            for a in view["accounts"]]
    widths = [max(width(r[i]) for r in rows) for i in range(3)] if rows else []
    for a, row in zip(view["accounts"], rows):
        lines.append("  " + "  ".join(pad(c, w) for c, w in zip(row, widths)) + "  " + row[3])
        if not a["usable"]:
            lines.append(f"  {'':{widths[0]}}  └ {a['state']}")
    if not rows:
        lines.append("  没有具名账号。")
    emit(args, view, "\n".join(lines))


def cmd_login(ctx, args):
    """在账号的环境里执行 harness 的登录命令。登录状态留在账号目录，不影响日常的登录。"""
    user_only(ctx, "login")
    acct = accounts.entry(ctx.catalog, args.account)
    if not acct.get("login"):
        raise Refused(f"账号 {args.account} 不需要在这里登录：{acct.get('about', '')}")
    env = accounts.environment(ctx, args.account, acct, ready=False)
    argv = acct["login"] + [a for a in args.rest if a != "--"]
    os.execvpe(argv[0], argv, {**ctx.environ, **env})


def cmd_attach(ctx, args):
    user_only(ctx, "attach")
    job, run = resolve(ctx, args.target)
    owned(ctx, job, "attach")
    if not ctx.in_rex:
        raise Refused("attach 需要在 Rex 里执行：它把焦点切到 Run 所在的 pane。")
    if run in (None, "r1"):
        who, block = "Main Run", (job.get("main") or {}).get("block")
        gone = not jobs.main_alive(job)
    else:
        record = runs.load(job, run)
        if record is None:
            raise Refused(f"Job {job['job']} 里没有 Run {run}。")
        who, block = f"Run {run}", record.get("block")
        gone = record["status"] == "closed"
    if not block or gone or rex.pane_state(block) == "gone":
        raise Refused(f"{who} 现在没有 pane。用 infra agent show 查看它的状态；"
                      "中断的 Run 用 infra agent resume 接回。")
    rex.focus(block)
    print(f"已切到 {who} 的 pane：{block}")


def cmd_close(ctx, args):
    by_job = {}
    for target in args.runs:
        job, run = resolve(ctx, target)
        if run in (None, "r1"):
            raise Refused("close 需要 Delegated Run 编号。")
        by_job.setdefault(job["job"], (job, []))[1].append(run)
    for job, run_ids in by_job.values():
        owned(ctx, job, "close", managed=True)
        runs.close(ctx, job, run_ids, force=args.force)
    print("已关闭：" + "、".join(args.runs))


def cmd_stop(ctx, args):
    user_only(ctx, "stop")
    job, _ = resolve(ctx, args.job)
    state, _ = generation.status(job)
    if state in ("obsolete", "legacy") and job["host"] == ctx.host:
        path = jobs.path(ctx, job["job"])
        if path.exists():
            with store.locked(path.parent):
                jobs.release(ctx, job)
                path.unlink(missing_ok=True)
        print(f"已清除本机登记：{job['job']}。Root 中的旧文件保留。")
        return
    owned(ctx, job, "stop")
    if job.get("bare"):
        with store.locked(jobs.path(ctx, job["job"]).parent):
            latest = jobs.load(ctx, job["job"])
            latest["status"] = "stopped"
            jobs.save(ctx, latest)
        jobs.release(ctx, job)
        print(f"Job {job['job']} 已停止。")
        return
    runs.reconcile(ctx, job)
    with generation.locked(job):
        summary = records.manifest(job)
        busy = runs.holding(job)
        if busy and not args.force:
            who = "、".join(f"{r['run']}（{r['role']}，{r['status']}）" for r in busy)
            raise Refused(f"还有没结束的 Delegated Run：{who}。等它们回报，或加 --force 终止它们。")
        runs.close_branch(job, runs.all_of(job), stopping=True)
        runs.occupancy(job)
        summary["status"] = "stopped"
        store.write(records.manifest_path(job), summary)
        records.journal(job, "job-stopped")
    jobs.release(ctx, job)
    print(f"Job {job['job']} 已停止。记录保留在 {records.job_dir(job)}")


def change_pause_state(ctx, args, *, action, before, after):
    not_from_delegated(ctx, action)
    job, run = resolve(ctx, args.job)
    if run not in (None, "r1") or (ctx.is_main and job["job"] != ctx.job):
        raise Refused(f"{action} 的对象只能是你自己的 Job 或用户指定的 Job。")
    owned(ctx, job, action)
    if job.get("bare"):
        raise Refused(f"裸会话没有受管 Job 状态，不能 {action}。")
    runs.reconcile(ctx, job)
    with generation.locked(job):
        summary = records.manifest(job)
        if summary["status"] != before:
            raise Refused(f"Job {job['job']} 的状态是 {summary['status']}，不能 {action}。")
        if after == "paused":
            holding = [o["run"] for o in runs.occupancy(job) if o["job"] == job["job"]]
            if holding:
                raise Refused("仍有子 Run 持有占用登记：" + "、".join(holding)
                              + "。等它们回报，或逐个 close。")
            snap = repos.snapshot(job["root"])
            runs.require_clean(snap, "暂停")
            summary["paused_heads"] = snap["heads"]
            message = f"Job {job['job']} 已暂停。继续之前不要再改项目文件。"
        else:
            if summary["access"] == "write":
                records.require_slot(job, ctx.host)
            changes = repos.moved(summary.pop("paused_heads"), repos.heads(job["root"]))
            lines = [f"{c['repo']}：{repos.short(c['from'])} → {repos.short(c['to'])}" for c in changes]
            message = (f"Job {job['job']} 已继续。先用 infra agent show 核对记录再继续。\n"
                       + ("暂停期间各仓 HEAD 的变化：\n" + "\n".join(lines) if lines
                          else "暂停期间各仓 HEAD 没有变化。"))
        summary["status"] = after
        store.write(records.manifest_path(job), summary)
        if after == "active" and summary["access"] == "write":
            records.mark_write_overlap(job)
        records.journal(job, f"job-{after}")
    print(message)
    if ctx.is_user:
        latest = jobs.load(ctx, job["job"])
        if latest and jobs.main_alive(latest) and (block := latest["main"].get("block")):
            try:
                rex.send(block, message)
            except Refused as e:
                print(f"提示：状态已更新。{e}", file=sys.stderr)


def cmd_pause(ctx, args):
    change_pause_state(ctx, args, action="pause", before="active", after="paused")


def cmd_unpause(ctx, args):
    change_pause_state(ctx, args, action="unpause", before="paused", after="active")


def cmd_reset(ctx, args):
    user_only(ctx, "reset")
    root = jobs.find_root(ctx.cwd)
    before = root and generation.current(root)
    if not before:
        raise Refused("这个目录没有可重置的一代。")
    base = records.agent_dir(root)
    print(f"Root：{root}\n当前一代：{generation.describe(before)}。\n任务材料：{base / 'jobs'}")
    print("这一代的所有 Job 都将失效，包括其它主机上的；仍在运行的进程不会因此停下。输入 yes 确认：", flush=True)
    if sys.stdin.readline().strip() != "yes":
        raise Refused("未确认重置。")
    with store.locked(base, "lock"):
        if generation.current(root) != before:
            raise Refused("确认期间已经换代，请重新预览。")
        new = generation.replace(root, ctx.host)
    print(f"已建立新一代 {new['generation']}。")


def cmd_unlock(ctx, args):
    user_only(ctx, "unlock")
    root = jobs.find_root(ctx.cwd)
    if root is None:
        raise Refused(f"{ctx.cwd} 不在任何 Root 之内，没有可清除的登记。")
    job = {"root": root, **(generation.current(root) or {})}
    if not job.get("generation"):
        raise Refused("没有当前代")
    generation.check(job)
    cleared = runs.unlock_preview(job)
    print(f"Root：{root}")
    for o in cleared:
        print(f"  占用登记：{o['job']}/{o['run']}（{o['access']}，主机 {o['host']}）")
    if not cleared:
        print("  没有登记。")
        return
    print("清除后，别的 Run 可以在仍有 agent 工作的 Root 上启动。输入 yes 确认：", end="", flush=True)
    if sys.stdin.readline().strip() != "yes":
        raise Refused("没有确认，什么都没有改动。")
    runs.unlock(job)
    print("已清除。")


def cmd_list(ctx, args):
    entries = jobs.all_local(ctx)
    root = jobs.find_root(ctx.cwd)
    if root:  # 当前 Root 下由别的主机启动的 Job
        known = {r["job"] for r in entries}
        for d in sorted((records.agent_dir(root) / "jobs").glob("*")):
            other = jobs.from_root(root, d.name) if d.is_dir() and d.name not in known else None
            if other:
                entries.append(other)
    known = {r["job"] for r in entries}
    for path in sorted((ctx.state / "locations").glob("*.json")):
        if path.stem not in known:
            job = jobs.locate(ctx, path.stem)
            if job:
                entries.append(jobs.from_root(job["root"], job["job"]) or job)
    for record in entries:
        state, _ = generation.status(record)
        if state == "current":
            record["status"] = records.status(record)
        elif state != "bare":
            record.setdefault("status", state)
        record["local"] = record["host"] == ctx.host
    if args.json:
        print(json.dumps(entries, ensure_ascii=False, indent=1))
        return
    for r in entries:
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
        job = jobs.load(ctx, job_id) or jobs.locate(ctx, job_id)
        if job and job.get("status") == "remote" and generation.status(job)[0] == "current":
            job = jobs.from_root(Path(job["root"]), job_id) or job
        if not job and root:
            job = jobs.from_root(root, job_id)
        if not job:
            raise Refused(f"找不到 Job {job_id}。用 infra agent list 查看可用的编号。")
        return job, run
    here = [j for j in jobs.all_local(ctx)
            if j["root"] == str(root or ctx.cwd) and generation.status(j)[0] in ("current", "bare")
            and records.status(j) in ("active", "paused")]
    if len(here) != 1:
        raise Refused("这里不能确定是哪个 Job，请给出编号。用 infra agent list 查看。")
    return here[0], run


def owned(ctx, job, action, *, managed=False):
    if job["host"] != ctx.host or ctx.environ.get("INFRA_AGENT_ELSEWHERE"):
        raise Refused(
            f"Job {job['job']} 归属主机 {job['host']}，{action} 只能在那台机器上执行。"
            "在这里可以用 list 和 show 查看。"
        )


    generation.check(job)
    if managed and job.get("bare"):
        raise Refused(f"裸会话没有 Delegated Run，不能 {action}。")
    if not jobs.path(ctx, job["job"]).is_file():
        raise Refused("找不到这个 Job 的本机进程登记，不能执行控制动作。")


def user_only(ctx, action):
    if not ctx.is_user:
        raise Refused(f"{action} 只能由用户执行，受管的 Run 不能调用。需要时请告诉用户。")


def not_from_delegated(ctx, action):
    if ctx.is_delegated:
        raise Refused(f"Delegated Run 不能调用 {action}。它只负责自己的工作并用 report 回报。")


def emit(args, data, text):
    print(json.dumps(data, ensure_ascii=False, indent=1) if args.json else text)


def delegating_job(ctx):
    job = caller_job(ctx)
    owned(ctx, job, "spawn")
    if not ctx.is_delegated and not job["delegates"]:
        raise Refused("这个 Run 没有委派权。")
    return job


def cmd_spawn(ctx, args):
    job = delegating_job(ctx)
    records.require_active(job)
    if ctx.is_delegated and not (runs.load(job, ctx.run) or {}).get("delegates"):
        raise Refused("这个 Delegated Run 没有委派权。")
    runs.reconcile(ctx, job)
    run = runs.spawn(ctx, job, role=args.role, workdir=args.workdir or ctx.cwd,
                     ticket=args.ticket, label=args.label, over_limit=args.over_limit,
                     harness=args.harness, account=args.account)
    print(run["run"])
    note_untracked(run)


def note_untracked(run):
    """未跟踪文件不拦委派，只列出来：写的 Run 可能把它们一起提交。"""
    untracked = run["rounds"][-1]["untracked"]
    if run["access"] == "write" and untracked:
        for repo, files in sorted(untracked.items()):
            print(f"提示：{repo} 有未跟踪文件：{'、'.join(files[:8])}{' 等' if len(files) > 8 else ''}",
                  file=sys.stderr)


def cmd_send(ctx, args):
    job, run = resolve(ctx, args.run)
    if run is None:
        raise Refused("send 要给出 Run 编号，例如 r2。用 infra agent show 查看。")
    owned(ctx, job, "send", managed=True)
    record = runs.send(ctx, job, run, args.message, over_limit=args.over_limit)
    print(f"已发给 {run}：第 {record['round']} 轮，running")
    note_untracked(record)


def env_job(ctx):
    token = ctx.environ.get("INFRA_AGENT_GENERATION")
    if not token:
        raise Refused("当前 Run 没有代号。")
    job = {"root": ctx.root, "generation": token, "job": ctx.job}
    generation.check(job)
    return job


def cmd_attention(ctx, args):
    """由 harness 的 hook 调用，不在 `infra` 的动作表里。不是 Delegated Run 就什么都不做；
    任何情况都不让 hook 失败。"""
    try:
        if ctx.is_delegated and ctx.root and ctx.job:
            runs.set_attention(env_job(ctx), ctx.run, None if args.reason == "clear" else args.reason)
    except (OSError, Refused):
        pass


def cmd_session(ctx, args):
    """由 harness 的 hook 调用：回报这个 Run 的会话编号。不是受管 Run 就什么都不做，也不让 hook 失败。"""
    try:
        if ctx.is_delegated and ctx.root and ctx.job:
            runs.set_session(env_job(ctx), ctx.run, args.session)
        elif ctx.is_main and ctx.job:
            job = jobs.load(ctx, ctx.job)
            if job and job.get("session") != args.session:
                if not job.get("bare"):
                    env_job(ctx)
                path = jobs.path(ctx, ctx.job)
                with store.locked(path.parent):
                    latest = store.read(path)
                    if latest and latest.get("status") != "stopped":
                        if not latest.get("bare"):
                            identity = env_job(ctx)
                            if identity["generation"] != latest["generation"]:
                                return
                        latest["session"] = args.session
                        jobs.save(ctx, latest)
    except (OSError, Refused):
        pass


def cmd_report(ctx, args):
    if not ctx.is_delegated:
        raise Refused("report 只能由 Delegated Run 调用，用来回报它这一轮的结果。")
    run = runs.report(env_job(ctx), ctx.run, args.verdict, sys.stdin.read())
    print(f"已回报：{run['run']} {args.verdict}")


def cmd_wait(ctx, args):
    job, _ = resolve(ctx)
    owned(ctx, job, "wait", managed=True)
    result = runs.wait(ctx, job, args.runs, timeout=args.timeout)
    lines = [f"{c['run']} {c['status']}" for c in result["changed"]]
    lines += [f"{a['run']} 需要用户处理：{a['about']}（pane {a['block']}）。请告诉用户，不要代答；"
              "之后再 wait 等它的结果。" for a in result["attention"]]
    lines = lines or ["超时，没有 Run 发生变化"]
    emit(args, result, "\n".join(lines) + "\n用 infra agent show <run 编号> 核对记录。")


def cmd_show(ctx, args):
    if not args.target and not ctx.job:
        root = jobs.find_root(ctx.cwd)
        current = root and generation.current(root)
        if current and current["protocol"] != generation.PROTOCOL:
            materials = str(records.agent_dir(root) / "jobs")
            emit(args, {"status": "incompatible", "current": current, "materials": materials},
                 f"协议不兼容，请执行 infra agent reset。当前一代：{generation.describe(current)}。任务材料：{materials}")
            return
    job, run = resolve(ctx, args.target)
    state, current = generation.status(job)
    if state == "unavailable":
        generation.check(job)
    if state == "legacy":
        raise Refused("旧格式的本机登记只支持 stop。")
    if state in ("incompatible", "obsolete"):
        materials = str(records.job_dir(job) if state == "obsolete" else records.agent_dir(job["root"]) / "jobs")
        about = "属于已失效的一代" if state == "obsolete" else "协议不兼容，请执行 infra agent reset"
        view = {"status": state, "current": current, "materials": materials}
        emit(args, view, f"{about}。任务材料：{materials}。当前一代：{generation.describe(current)}")
        return
    if state == "bare":
        view = {**job, "runs": [], "occupancy": []}
        emit(args, view, render_job(view))
        return
    summary = records.manifest(job)
    main = {
        **{key: summary[key] for key in ("role", "access", "status", "harness", "workdir")},
        "run": "r1", "run_dir": str(runs.run_dir(job, "r1")), "account": job.get("account"),
        "block": (job.get("main") or {}).get("block"),
    }
    if ctx.host != job["host"] or ctx.environ.get("INFRA_AGENT_ELSEWHERE"):
        main["liveness"] = "存活未核实"
    elif job.get("main") and not jobs.main_alive(job):
        main["liveness"] = "Main Run 的进程已不在"
    if summary.get("review_start"):
        main["review"] = runs.review_snapshot(
            summary["review_start"], repos.heads(job["root"]), overlap=summary["write_overlap"])
    if run == "r1":
        emit(args, main, render_run(main))
        return
    if run:
        view = runs.load(job, run)
        if view is None:
            raise Refused(f"Job {job['job']} 里没有 Run {run}。")
        runs.display(ctx, job, [view])
    else:
        view = {**job, "status": summary["status"], "main_run": main,
                "delegations": summary.get("delegations", 0),
                "occupancy": runs.occupancy(job, observe=ctx),
                "runs": runs.display(ctx, job, runs.all_of(job))}
    emit(args, view, render_run(view) if run else render_job(view))


def via(record):
    """记录用的 harness 和账号；老记录没有这两项时不显示。"""
    parts = [record.get("harness"), record.get("account") and f"账号 {record['account']}"]
    parts = [p for p in parts if p]
    return f"  {' '.join(parts)}" if parts else ""


def render_run(r):
    round_label = f"  第 {r['round']} 轮" if "round" in r else ""
    lines = [f"{r['run']}  {r['role']}（{r['access']}）  {r['status']}{round_label}{via(r)}",
             f"  Workdir：{r['workdir']}", f"  pane：{r.get('block') or '无'}"]
    if r.get("run_dir"):
        lines.append(f"  本 Run 的目录：{r['run_dir']}")
    if r.get("ticket"):
        lines.append(f"  票据：{r['ticket'].splitlines()[0]}")
    if r.get("liveness"):
        lines.append("  " + r["liveness"])
    if r.get("devenv"):
        lines.append(f"  开发环境：{r['devenv']}")
    if r.get("attention"):
        lines.append(f"  需要用户处理：{r['attention']['about']}")
    if r["status"] == "interrupted":
        lines.append("  进程中断后已接回，对话还在：用 send 让它继续，或者 close")
    for rep in r.get("reports", []):
        lines.append(f"  第 {rep['round']} 轮回报 {rep['verdict']}：{rep['evidence']}")
        changes = rep.get("changes")
        if changes is not None:
            for c in changes["repos"]:
                lines.append(f"    {c['repo']}：{repos.short(c['from'])} → {repos.short(c['to'])}")
            if not changes["repos"]:
                lines.append("    没有新的提交")
            for repo in changes["uncommitted"]:
                lines.append(f"    {repo} 留有未提交的修改")
    review = r.get("review")
    if review and review["uncommitted"]:
        lines.append("  这次审阅针对的是未提交状态")
    if (review or {}).get("write_overlap"):
        lines.append("  期间同一个 Root 有执行中的写 Job")
    for reason in (review or {}).get("stale", []):
        lines.append(f"  审阅已过期：{reason}")
    return "\n".join(lines)


def render_job(v):
    lines = [
        f"Job {v['job']}  {v['status']}  Role {v['role'] or '无'}  主机 {v['host']}{via(v)}",
        f"  Root：{v['root']}",
        f"  开发环境：{v.get('devenv', '未记录')}",
        f"  记录目录：{records.job_dir(v)}",
    ]
    if "main_run" in v:
        lines.append(render_run(v["main_run"]))
    held = "、".join(f"{o['job']}/{o['run']}（{o['access']}）" for o in v["occupancy"])
    lines.append(f"  占用登记：{held or '无'}")
    if v["runs"]:
        def children(parent, indent):
            for r in v["runs"]:
                if r["parent"] == parent:
                    lines.extend(indent + line for line in render_run(r).splitlines())
                    children(r["run"], indent + "  ")
        children("r1", "  ")
    else:
        lines.append("没有 Delegated Run。")
    return "\n".join(lines)


def parser():
    p = argparse.ArgumentParser(prog="infra agent")
    # 由 `infra` 在动作名之前传入，不是给使用者的参数
    p.add_argument("--env-activate", help=argparse.SUPPRESS)
    sub = p.add_subparsers(dest="action", required=True)

    s = sub.add_parser("run", help="在当前终端启动一个 agent 会话")
    mode = s.add_mutually_exclusive_group()
    mode.add_argument("--role", default="orchestrator")
    mode.add_argument("--bare", action="store_true", help="直接启动原生会话，不登记 Job；-- 后的参数传给 harness")
    s.add_argument("--harness", help="用哪个 agent 程序，默认见 infra agent accounts")
    s.add_argument("--account", help="用哪个具名账号；省略时用该 agent 程序日常的登录")
    s.add_argument("--force", action="store_true", help="首次建代时越过第 5 片遗留的 Task 锁和占用登记")
    s.add_argument("--continue-from", metavar="JOB", help="新开 Job 接续同一 Root 下的旧材料")
    s.add_argument("rest", nargs=argparse.REMAINDER, metavar="-- 原生参数")
    s.set_defaults(fn=cmd_run)

    s = sub.add_parser("resume", help="把中断的会话接回来")
    s.add_argument("target", nargs="?")
    s.set_defaults(fn=cmd_resume)

    s = sub.add_parser("accounts", help="列出 agent 程序和具名账号")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_accounts)

    s = sub.add_parser("login", help="登录一个具名账号（每台机器一次）")
    s.add_argument("account")
    s.add_argument("rest", nargs=argparse.REMAINDER, metavar="-- 参数",
                   help="原样交给登录命令的参数，例如远程登录时的 -- --device-auth")
    s.set_defaults(fn=cmd_login)

    s = sub.add_parser("attach", help="把焦点切到某个 agent 所在的终端面板")
    s.add_argument("target", nargs="?", help="会话 j1 切到主 agent，r2 或 j1/r2 切到子 agent")
    s.set_defaults(fn=cmd_attach)

    s = sub.add_parser("close", help="关闭子 agent 的终端面板")
    s.add_argument("runs", nargs="+", metavar="RUN")
    s.add_argument("--force", action="store_true", help="终止还在运行的子 agent")
    s.set_defaults(fn=cmd_close)

    s = sub.add_parser("stop", help="结束一个会话")
    s.add_argument("job")
    s.add_argument("--force", action="store_true", help="同时终止还在运行的子 agent")
    s.set_defaults(fn=cmd_stop)

    sub.add_parser("reset", help="预览并重置整代，保留任务材料").set_defaults(fn=cmd_reset)

    s = sub.add_parser("unlock", help="强制解除当前 Root 的占用登记（只限用户本人）")
    s.set_defaults(fn=cmd_unlock)

    s = sub.add_parser("list", help="列出会话")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_list)

    s = sub.add_parser("pause", help="暂停 Job 并释放写 Job 名额")
    s.add_argument("job", nargs="?", help="Job 编号，省略时取当前 Job")
    s.set_defaults(fn=cmd_pause)

    s = sub.add_parser("unpause", help="继续暂停的 Job 并核对各仓 HEAD")
    s.add_argument("job", nargs="?", help="Job 编号，省略时取当前 Job")
    s.set_defaults(fn=cmd_unpause)

    s = sub.add_parser("spawn", help="委派一个子 agent 去做一部分工作")
    s.add_argument("--role", required=True)
    s.add_argument("--workdir")
    s.add_argument("--harness", help="用哪个 agent 程序，默认和主 agent 相同")
    s.add_argument("--account", help="用哪个具名账号；它决定用哪个 agent 程序")
    s.add_argument("--label", help="子任务名，用作标签页标题，默认取票据首行的前 24 个字符")
    s.add_argument("--over-limit", action="store_true", help="用户同意之后，越过委派数量的上限")
    s.add_argument("ticket", help="交给它的票据或说明")
    s.set_defaults(fn=cmd_spawn)

    s = sub.add_parser("send", help="给回报过的子 agent 发新的指令或答复")
    s.add_argument("run", metavar="RUN")
    s.add_argument("--over-limit", action="store_true", help="用户同意之后，越过轮次或委派数量的上限")
    s.add_argument("message", help="指令或答复")
    s.set_defaults(fn=cmd_send)

    s = sub.add_parser("report", help="子 agent 回报这一轮的结果，正文从标准输入读取")
    s.add_argument("verdict", choices=["done", "failed", "blocked"])
    s.set_defaults(fn=cmd_report)

    s = sub.add_parser("attention", help=argparse.SUPPRESS)  # 给 harness 的 hook 用
    s.add_argument("reason", choices=[*runs.ATTENTION, "clear"])
    s.set_defaults(fn=cmd_attention)

    s = sub.add_parser("session", help=argparse.SUPPRESS)  # 给 harness 的 hook 用
    s.add_argument("session")
    s.set_defaults(fn=cmd_session)

    s = sub.add_parser("wait", help="等待子 agent 的状态变化")
    s.add_argument("runs", nargs="+", metavar="RUN")
    s.add_argument("--timeout", type=float, help="最多等待的秒数")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_wait)

    s = sub.add_parser("show", help="查看一个会话或其中某个 agent 的记录")
    s.add_argument("target", nargs="?", help="会话 j1、agent r2 或 j1/r2；省略时是当前会话")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_show)
    return p


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        args.fn(Context(activate=args.env_activate), args)
    except Refused as e:
        print(f"拒绝：{e}", file=sys.stderr)
        return 1
    return 0
