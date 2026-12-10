"""与 Rex 的全部交互，都经 `rex` 命令行。"""
import json
import subprocess

from .context import Refused


def _rex(*args):
    return subprocess.run(["rex", *args], capture_output=True, text=True)


def new_window(label, *, cwd, env, argv):
    """在当前 session 新开一个不抢焦点的标签页运行 argv，进程退出后保留。"""
    envs = [x for k, v in sorted(env.items()) for x in ("--env", f"{k}={v}")]
    p = _rex("window", "new", label, "--focus=false", "--keep-open", "-c", str(cwd),
             *envs, "--json", "--", *argv)
    if p.returncode != 0:
        raise Refused(f"Rex 没能开出标签页：{p.stderr.strip()}")
    made = json.loads(p.stdout)
    return made["window_id"], made["block_ids"][0]


def pane_state(block):
    """alive：进程还在；exited：进程已退出而 pane 保留；gone：pane 已不在。"""
    p = _rex("wait", block, "--for", "200ms", "--json")
    if p.stdout.strip().startswith("{"):
        return "exited"
    if "not found" in p.stderr:
        return "gone"
    return "alive"


def close_window(window):
    _rex("window", "close", window)
