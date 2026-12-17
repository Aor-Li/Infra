"""把「怎样恢复这个 Run」报给终端（Program Resume，OSC 7577），Rex server 重启后据此把它接回来。

上报的命令固定是 `infra agent resume <编号>`：身份全在参数里，Rex 恢复时不带原来的环境变量。
Rex 只信任「上报的进程就是这条命令启动的程序」的记录（实测 2026-12-10，Rex 1.0.2-preview.1）：
  - 归属进程必须是一直活着的 `infra` 进程。`infra` 把自己 exec 成别的程序之后再报，得到 program_differs。
    所以 `infra agent run / resume` 不 exec（见 trait/cli/agent/agent.nix 的 stay），这里沿父进程链找到它。
  - harness 在 `infra` 之下运行。按 Rex 的文档，在非 shell 的程序之下运行的进程，它自己的恢复上报是
    wrapped、不被信任，同一个 Run 因此不会被启动两份；另外把 token 从 harness 的环境里去掉，按环境
    变量取 token 的上报者根本报不出来。实测（2026-12-11，Claude Code 2.1.337）：两个 pane 的记录里都只有
    `infra` 这一条，Claude 自己的上报没有出现。
  - pane 和标签页的编号在 Rex 重启后不变；`rex window new --env` 给的变量会和 pane 一起保存并恢复。
  - 还需要一条信任规则（resume.trust.infra，见 ../automation.nix），以及一个启动文件不把自己换成别的
    shell 的登录 shell（见 trait/dev/shell/shell.nix 的 execFish）。
协议：https://www.superlogical.com/rex/docs/build/program-resume

恢复统一由 `infra agent resume <编号>` 负责（Job 编号接回 Main Run，`<job>/<run>` 接回 Delegated Run）。
spawn 开出的标签页里跑的就是这条命令：第一次进入是启动，之后再进入是接回，启动命令都在那一刻拼出来。
程序向 Rex 上报这条命令，身份全在参数里（Rex 恢复时不带原来的环境变量）；Rex 怎样才肯执行它、harness
自己的恢复上报为什么不会让同一个 Run 启动两份，见 agentctl/restore.py。启动时预定会话编号并记进记录
（`claude --session-id <uuid>`），恢复用 `--resume <uuid>`。
接回后：Main Run 先 show 对账。Delegated Run 回报过的状态不变；没回报的记为 interrupted 并保留占用
登记，由 Main Run 决定 send 让它继续还是 close。Rex 没能接回的，对账时记为 exited；之后才被接回（或
用户手动 resume）时改记 interrupted，占用登记重新取，取不到就拒绝。
在 Root 下不带编号执行 resume，接回该 Root 下没有存活 Main Run 的 Job。
Rex 恢复程序要三个条件，缺一个 pane 里就只剩 shell：../automation.nix 末尾的信任规则（写进 Rex 的 init.lua，改动后要
`rex config reload` 或重启 server）；`infra` 在登录 shell 的 PATH 上；登录 shell 的启动文件不把自己换成
别的 shell，也不在第一个提示符处启动别的前台程序（见 trait/dev/shell/shell.nix 的 execFish、
trait/env/runtime/devenv.nix 的 bash hook）。Rex 对同一条保存的记录只试一次。
"""
import base64
import hashlib
import os
import time
from pathlib import Path

ENTRY = ["infra", "agent", "resume"]
TOKEN = "OSC7577_TOKEN"


def _cmdline(pid):
    try:
        return Path(f"/proc/{pid}/cmdline").read_bytes().decode(errors="replace").split("\0")
    except OSError:
        return []


def _parent(pid):
    try:
        return int(Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[1])
    except (OSError, ValueError, IndexError):
        return 0


def owner():
    """父进程链上的 `infra`：脚本由解释器运行，名字在命令行的前两项里。找不到就不上报。"""
    pid = os.getppid()
    for _ in range(6):
        if pid <= 1:
            return None
        if any(os.path.basename(a) == ENTRY[0] for a in _cmdline(pid)[:2]):
            return pid
        pid = _parent(pid)
    return None


def report(ctx, target, cwd):
    """上报恢复命令。不在支持这个协议的终端里、或者不是经 `infra` 启动的，就什么都不做。"""
    token = ctx.environ.get(TOKEN)
    pid = owner() if token else None
    if not pid:
        return False
    b64 = lambda s: base64.b64encode(str(s).encode()).decode()
    body = (f"pid={pid}:time={int(time.time())}:argv={','.join(b64(a) for a in [*ENTRY, target])}"
            f":cwd={b64(cwd)}")
    mac = hashlib.sha256(f"{body}:{token}".encode()).hexdigest()
    try:
        with open(ctx.environ.get("INFRA_AGENT_TTY") or "/dev/tty", "w") as tty:
            tty.write(f"\033]7577;{body}:mac={mac}\033\\")
    except OSError:
        return False
    return True


def harness_env(ctx, job, run):
    """交给 harness 的环境：带上 Run 的身份；去掉恢复上报的 token 和本次调用用的 harness 表
    （之后的 spawn / resume 一律用当时的 generation）。"""
    env = {k: v for k, v in ctx.environ.items() if k not in (TOKEN, "INFRA_AGENT_CATALOG")}
    if job.get("generation"):
        env["INFRA_AGENT_GENERATION"] = job["generation"]
    return {**env, "INFRA_AGENT_JOB": job["job"], "INFRA_AGENT_RUN": run, "INFRA_AGENT_ROOT": job["root"]}
