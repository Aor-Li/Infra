"""Root 下各仓的状态：Root 所在仓加登记过的 submodule。

程序据此做三件事：委派写之前的干净检查、写的 Run 启动和回报时的 HEAD 对比、审阅是否过期。
没有登记为 submodule 的手工 clone 发现不了。所有 git 调用都只读。
"""
import os
import subprocess
from pathlib import Path


def _git(repo, *args):
    # GIT_OPTIONAL_LOCKS=0：status 不去刷新 index，在只读的沙箱里也能跑
    return subprocess.run(
        ["git", "-C", str(repo), *args], capture_output=True, text=True,
        env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"},
    )


def worktree_root(cwd):
    from .context import Refused
    top = _git(cwd, "rev-parse", "--show-toplevel")
    if top.returncode == 0:
        return Path(top.stdout.rstrip("\n")).resolve()
    if _git(cwd, "rev-parse", "--git-dir").returncode == 0:
        trees = _git(cwd, "worktree", "list").stdout.strip()
        raise Refused(f"{cwd} 是 git 数据目录或 bare 仓顶层。请在工作区启动：\n{trees}")
    return cwd


def under(root):
    """Root 所在仓和它已初始化的 submodule（递归）。Root 不在 git 仓里时为空。"""
    p = _git(root, "rev-parse", "--show-toplevel")
    if p.returncode != 0:
        return []
    top = Path(p.stdout.strip())
    found = [top]
    for line in _git(top, "submodule", "status", "--recursive").stdout.splitlines():
        if line.startswith("-"):  # 没有初始化，磁盘上没有它的工作区
            continue
        path = line[1:].split(" ", 1)[1]
        if path.endswith(")"):  # 末尾的「 (describe 结果)」
            path = path.rsplit(" (", 1)[0]
        found.append(top / path)
    return found


def heads(root):
    """各仓的 HEAD。还没有提交的仓记为 None。"""
    result = {}
    for repo in under(root):
        p = _git(repo, "rev-parse", "--verify", "-q", "HEAD")
        result[str(repo)] = p.stdout.strip() or None
    return result


def snapshot(root):
    """各仓的 HEAD、已跟踪文件的未提交修改（含暂存）、未跟踪文件。

    submodule 条目一律跳过：指针变化不算未提交修改，子仓自己的内容在它自己那一项里检查。
    """
    snap = {"heads": heads(root), "dirty": {}, "untracked": {}}
    for repo in snap["heads"]:
        dirty, untracked = [], []
        for line in _git(repo, "status", "--porcelain=v2").stdout.splitlines():
            kind = line[0]
            if kind == "?":
                untracked.append(line[2:])
            elif kind in "12u":
                fields = line.split(" ")
                if fields[2].startswith("S"):
                    continue
                # 普通条目路径在第 9 个字段，改名在第 10 个，冲突在第 11 个
                dirty.append(line.split(" ", {"1": 8, "2": 9, "u": 10}[kind])[-1].split("\t")[0])
        if dirty:
            snap["dirty"][repo] = dirty
        if untracked:
            snap["untracked"][repo] = untracked
    return snap


def moved(before, after):
    """两次 HEAD 记录之间变了的仓。"""
    return [
        {"repo": repo, "from": before.get(repo), "to": after.get(repo)}
        for repo in sorted(set(before) | set(after))
        if before.get(repo) != after.get(repo)
    ]


def short(sha):
    return sha[:9] if sha else "无提交"
