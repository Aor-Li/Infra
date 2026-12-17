"""与 Rex 的全部交互，都经 `rex` 命令行。"""
import json
import subprocess

from .context import Refused


def _rex(*args, stdin=None):
    return subprocess.run(["rex", *args], capture_output=True, text=True, input=stdin)


def new_window(label, *, caller_block, cwd, argv):
    """在当前 session 新开一个不抢焦点的标签页运行 argv，进程退出后保留。
    不用 --env 传身份：Rex 把它和 pane 一起保存，重启后还在，而恢复命令的身份全在参数里。"""
    # TODO: 分屏（在调用者的 pane 旁边开）。要和 runs.end 的按 pane 回收一起做，见 automation.nix 的「之后」。
    p = _rex("window", "new", label, "-s", caller_block, "--focus=false", "--keep-open", "-c", str(cwd),
             "--json", "--", *argv)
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
    result = _rex("window", "close", window)
    if result.returncode and not (window in result.stderr and "not found" in result.stderr):
        raise Refused(f"Rex 未能关闭 {window}：{result.stderr.strip()}")


def send(block, text):
    """把一段文字作为一次输入提交给 pane 里的 harness。正文走标准输入，不受开头字符影响。"""
    p = _rex("send", "--submit", "-b", block, stdin=text)
    if p.returncode != 0:
        raise Refused(f"Rex 没能把输入送进 {block}：{p.stderr.strip()}")


def window_of(block):
    """pane 所在的标签页。Rex 重启后 block 和 window 的编号不变；用户手动接回时可能换了 pane。"""
    p = _rex("block", "inspect", block, "--json")
    try:
        return json.loads(p.stdout)["block"]["window_id"]
    except (ValueError, KeyError):
        return None


def focus(block):
    """把焦点移到这个 pane。完整的 block 编号同时用来定位它所在的 session。"""
    p = _rex("focus", "-s", block, block)
    if p.returncode != 0:
        raise Refused(f"Rex 没能切到 {block}：{p.stderr.strip()}")
