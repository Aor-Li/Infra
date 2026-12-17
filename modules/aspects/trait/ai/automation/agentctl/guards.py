"""三个计数护栏。触发时拒绝，要求先取得用户同意；带 --over-limit 的重试放行并记入 journal。

程序无法验证同意，这是防止失控的委派，不是安全边界。上限来自 harness 表的 limits，缺省见 DEFAULT。

  护栏      同时存活 6、累计委派 30 按整个 Job 算，覆盖整棵树；一个 Run 的轮次 5。这三个可以越过：
            中间层触发时按 blocked 向上回报，逐层传到 Main Run 由它问用户；同意后用 send 把答复逐层传回
            去，由原来那个 Run 带 --over-limit 重试。同意经过几层转述，程序仍然无法验证。
            深度护栏默认 3（Main Run 的子 Run 是第 1 层），是硬上限，不接受 --over-limit：Role 之间
            谁能委派谁可以成环，不在求值期禁止，碰到深度上限就说明在绕圈。要更深的链改 settings。
"""
from .context import Refused

DEFAULT = {"live_runs": 6, "rounds": 5, "delegations": 30}


def check(ctx, manifest, *, live=None, round=None, over_limit=False):
    """live：新开 Run 时，这个 Job 现在存活的 Delegated Run 数。round：发起新一轮时，Run 已跑的轮次。
    返回被越过的护栏（没有越过时为空）。调用者要持有 Root 的锁。"""
    limits = {**DEFAULT, **ctx.catalog.get("limits", {})}
    hit = []
    if live is not None and live >= limits["live_runs"]:
        hit.append(f"这个 Job 同时存活的 Delegated Run 已有 {live} 个（上限 {limits['live_runs']}）")
    if round is not None and round >= limits["rounds"]:
        hit.append(f"这个 Run 已经跑了 {round} 轮（上限 {limits['rounds']}）")
    used = manifest.get("delegations", 0)
    if used >= limits["delegations"]:
        hit.append(f"累计委派已有 {used} 次（上限 {limits['delegations']}）")
    if hit and not over_limit:
        raise Refused(
            "；".join(hit) + "。先向用户说明现在的情况并取得同意，同意后带 --over-limit 重试。"
            + ("用完的 Run 先 close 也能腾出名额。" if live is not None else "")
        )
    return hit


def count(manifest):
    manifest["delegations"] = manifest.get("delegations", 0) + 1
