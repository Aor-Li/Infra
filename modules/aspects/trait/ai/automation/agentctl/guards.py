"""三个计数护栏。触发时拒绝，要求先取得用户同意；带 --over-limit 的重试放行并记入 journal。

程序无法验证同意，这是防止失控的委派，不是安全边界。上限来自 harness 表的 limits，缺省见 DEFAULT。
"""
from .context import Refused

DEFAULT = {"live_runs": 6, "rounds": 5, "delegations": 30}


def _tally(manifest):
    """累计委派次数记在进行中的 Task 上；没有 Task 时记在 Job 上。"""
    tasks = manifest.get("tasks") or []
    return tasks[-1] if tasks and tasks[-1]["status"] == "active" else manifest


def check(ctx, manifest, *, live=None, round=None, over_limit=False):
    """live：新开 Run 时，这个 Job 现在存活的 Delegated Run 数。round：发起新一轮时，Run 已跑的轮次。
    返回被越过的护栏（没有越过时为空）。调用者要持有 Root 的锁。"""
    limits = {**DEFAULT, **ctx.catalog.get("limits", {})}
    hit = []
    if live is not None and live >= limits["live_runs"]:
        hit.append(f"这个 Job 同时存活的 Delegated Run 已有 {live} 个（上限 {limits['live_runs']}）")
    if round is not None and round >= limits["rounds"]:
        hit.append(f"这个 Run 已经跑了 {round} 轮（上限 {limits['rounds']}）")
    used = _tally(manifest).get("delegations", 0)
    if used >= limits["delegations"]:
        hit.append(f"累计委派已有 {used} 次（上限 {limits['delegations']}）")
    if hit and not over_limit:
        raise Refused(
            "；".join(hit) + "。先向用户说明现在的情况并取得同意，同意后带 --over-limit 重试。"
            + ("用完的 Run 先 close 也能腾出名额。" if live is not None else "")
        )
    return hit


def count(manifest):
    tally = _tally(manifest)
    tally["delegations"] = tally.get("delegations", 0) + 1
