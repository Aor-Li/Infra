"""infra repo 的查看与同步；术语（托管仓、常驻仓、同步由谁负责）见 trait/repo/repo.nix。

不在 PATH 上，由 `infra repo <动作>` 调用（trait/cli/repo/repo.nix）。

  status [--fetch]   每个常驻仓的未提交、未推送、落后；Infra 另显示 switch 的版本与工作区的关系。
                     默认不联网，落后数来自上一次 fetch；--fetch 先取远端。只读，不改任何东西。
  sync               对同步由 git 负责的常驻仓：fetch，然后仅在「工作区干净且只落后」时快进。
                     其余情况只报告——绝不自动提交、合并、推送。
                     对仓内自管的常驻仓只查看：不 fetch、不动工作区、不动分支指针。

退出码：0 = 命令本身都成功（有漂移不算失败）；1 = 有 git 命令失败；2 = 用法错误。
"""

import json
import os
import subprocess
import sys

RESIDENTS = json.loads(r'''@residents@''')
# 构建本机当前配置的 Infra 版本：提交号，或「提交号-dirty」，取不到时为 None
SWITCHED = json.loads(r'''@switched@''')

ACCESS = {"rw": "可写", "ro": "只读"}
SYNC = {"git": "git 同步", "self": "仓内自管"}


def git(path, *args):
    """返回 (是否成功, 标准输出)；失败时标准错误原样交给使用者看。"""
    done = subprocess.run(["git", "-C", path, *args], text=True, stdout=subprocess.PIPE)
    return done.returncode == 0, done.stdout.strip()


def quiet(path, *args):
    done = subprocess.run(
        ["git", "-C", path, *args], text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
    )
    return done.returncode == 0, done.stdout.strip()


def short(path):
    return path.replace(os.path.expanduser("~"), "~", 1)


def head(repo):
    print(f"{repo['name']}  {short(repo['path'])}  [{ACCESS[repo['access']]} · {SYNC[repo['sync']]}]")


def present(repo):
    if os.path.exists(os.path.join(repo["path"], ".git")):
        return True
    legacy = repo["legacyPath"]
    if legacy is not None and os.path.exists(os.path.join(legacy, ".git")):
        print(f"  仍在旧位置 {short(legacy)}，运行 infra repo ensure 查看迁移步骤")
    else:
        print("  缺失，运行 infra repo ensure 补齐")
    return False


def state(path):
    """工作区相对上游的状态；没有上游时 ahead / behind 为 None。"""
    _, branch = quiet(path, "symbolic-ref", "--short", "-q", "HEAD")
    _, porcelain = quiet(path, "status", "--porcelain")
    dirty = len(porcelain.splitlines())
    has_upstream, upstream = quiet(path, "rev-parse", "--abbrev-ref", "@{u}")
    ahead = behind = None
    if has_upstream:
        _, counts = quiet(path, "rev-list", "--left-right", "--count", "HEAD...@{u}")
        ahead, behind = (int(n) for n in counts.split())
    return {
        "branch": branch or "（游离 HEAD）",
        "dirty": dirty,
        "upstream": upstream if has_upstream else None,
        "ahead": ahead,
        "behind": behind,
    }


def describe(st):
    parts = [f"未提交 {st['dirty']}"]
    if st["upstream"] is None:
        parts.append("没有上游分支")
    else:
        parts += [f"未推送 {st['ahead']}", f"落后 {st['behind']}"]
    return f"  {st['branch']}：" + " · ".join(parts)


def describe_switch(path):
    """Infra 专有：switch 的版本与工作区 HEAD 的关系。"""
    if SWITCHED is None:
        return "  switch：版本未知（构建时取不到提交号）"
    dirty = SWITCHED.endswith("-dirty")
    rev = SWITCHED.removesuffix("-dirty")
    note = "，且当时工作区有未提交改动" if dirty else ""
    known, _ = quiet(path, "cat-file", "-e", f"{rev}^{{commit}}")
    if not known:
        return f"  switch：{rev[:7]} 不在本仓历史里{note}"
    _, counts = quiet(path, "rev-list", "--left-right", "--count", f"{rev}...HEAD")
    only_switched, only_head = (int(n) for n in counts.split())
    if only_switched == 0 and only_head == 0:
        return f"  switch：与工作区的提交一致（{rev[:7]}）{note}"
    if only_switched == 0:
        return f"  switch：{rev[:7]}，落后工作区 {only_head} 个提交{note}"
    if only_head == 0:
        return f"  switch：{rev[:7]}，比工作区新 {only_switched} 个提交{note}"
    return f"  switch：{rev[:7]}，与工作区分叉（各有 {only_switched} / {only_head} 个提交）{note}"


def status(args):
    if any(a != "--fetch" for a in args):
        print("用法：infra repo status [--fetch]", file=sys.stderr)
        return 2
    fetch = "--fetch" in args
    ok = True
    for repo in RESIDENTS:
        head(repo)
        if not present(repo):
            continue
        if fetch:
            fetched, _ = git(repo["path"], "fetch", "--quiet")
            if not fetched:
                print("  fetch 失败，下面的落后数来自上一次 fetch")
                ok = False
        print(describe(state(repo["path"])))
        if repo["name"] == "Infra":
            print(describe_switch(repo["path"]))
    if not fetch:
        print("\n未联网：落后数来自上一次 fetch，加 --fetch 先取远端。")
    return 0 if ok else 1


def sync_one(repo):
    """返回 git 命令是否都成功。"""
    path = repo["path"]
    if repo["sync"] == "self":
        print(describe(state(path)))
        print("  仓内自管，未改动")
        return True
    fetched, _ = git(path, "fetch", "--quiet")
    if not fetched:
        print("  fetch 失败，未改动")
        return False
    st = state(path)
    print(describe(st))
    if st["upstream"] is None:
        print("  没有上游分支，未改动")
    elif st["behind"] == 0:
        print("  不落后，无需快进")
    elif st["dirty"] > 0:
        print("  有未提交改动，未快进")
    elif st["ahead"] > 0:
        print("  与上游分叉（本地有未推送的提交），未快进")
    else:
        merged, _ = git(path, "merge", "--ff-only", "--quiet", "@{u}")
        print(f"  已快进 {st['behind']} 个提交" if merged else "  快进失败")
        return merged
    return True


def sync(args):
    if args:
        print("用法：infra repo sync", file=sys.stderr)
        return 2
    ok = True
    for repo in RESIDENTS:
        head(repo)
        if present(repo):
            ok = sync_one(repo) and ok
    return 0 if ok else 1


def main():
    # 与 git 自己的输出按时间顺序交错，而不是等缓冲区满
    sys.stdout.reconfigure(line_buffering=True)
    actions = {"status": status, "sync": sync}
    if len(sys.argv) < 2 or sys.argv[1] not in actions:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    if any(a in ("-h", "--help") for a in sys.argv[2:]):
        print(__doc__.strip())
        return 0
    return actions[sys.argv[1]](sys.argv[2:])


if __name__ == "__main__":
    sys.exit(main())
