"""infra repo 的查看、同步与登记表；术语（托管仓、常驻仓、开发仓、阅读仓、同步由谁负责）见
trait/repo/repo.nix，登记表的形态与取舍见 trait/cli/repo/repo.nix。

不在 PATH 上，由 `infra repo <动作>` 调用（trait/cli/repo/repo.nix）。

  status [--fetch]   每个常驻仓的未提交、未推送、落后；Infra 另显示 switch 的版本与工作区的关系。
                     登记表里的仓：开发仓逐个工作区列出未提交与未推送，阅读仓显示是否落后，
                     未 clone 的标出。默认不联网，落后数来自上一次 fetch；--fetch 先取远端。
                     只读，不改任何东西。
  sync               对同步由 git 负责的常驻仓：fetch，然后仅在「工作区干净且只落后」时快进。
                     其余情况只报告——绝不自动提交、合并、推送。
                     对仓内自管的常驻仓只查看：不 fetch、不动工作区、不动分支指针。
                     不作用于登记表里的仓。
  ensure             不带参数：转给常驻仓的补齐程序（trait/repo）。
  ensure <登记名>…   把登记表里的仓 clone 到 <托管仓根目录>/<登记名>/：开发仓是 bare 布局
                     （复用 `infra repo clone`）并建好默认分支的工作区，阅读仓是普通 clone。
                     用机器上已有的凭据。已在原处的不动。
  add <登记名> <地址> --dev|--read
                     写入登记表（整体重新加密）。不提交、不推送、不 clone。
  remove <登记名>    从登记表删除。不动任何已 clone 的目录。

登记表相关的动作需要本机的 age 私钥；没有时报告本机不可用，status 只是略过登记表。

退出码：0 = 命令本身都成功（有漂移不算失败）；1 = 有 git 命令失败；2 = 用法错误。
"""

import json
import os
import re
import subprocess
import sys

RESIDENTS = json.loads(r'''@residents@''')
# 构建本机当前配置的 Infra 版本：提交号，或「提交号-dirty」，取不到时为 None
SWITCHED = json.loads(r'''@switched@''')

# 托管仓的根目录
BASE = r'''@base@'''
# 登记表密文与 sops 规则文件：都指向 Infra 的工作区而不是 store，拉取 Infra 后不经 switch 就生效
REGISTRY = r'''@registry@'''
SOPS_CONFIG = r'''@sopsConfig@'''
SOPS = r'''@sops@'''
# bare 布局的克隆程序（`infra repo clone` 背后的那个）与常驻仓的补齐程序
CLONE = r'''@clone@'''
ENSURE = r'''@ensure@'''

# 与 sops-nix 的用户级私钥同一处（trait/security/secrets）。显式指定：sops 在 macOS 上的默认位置
# 是 ~/Library/Application Support/sops/age/keys.txt，不是这里。
AGE_KEY = os.environ.get("SOPS_AGE_KEY_FILE") or os.path.expanduser("~/.config/sops/age/keys.txt")

KIND = {"dev": "开发仓", "read": "阅读仓"}
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")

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


class Unavailable(Exception):
    """登记表在本机用不了；消息是给使用者看的原因。"""


def sops(*args, stdin=None):
    if not os.path.exists(AGE_KEY):
        raise Unavailable(f"本机没有 age 私钥（{short(AGE_KEY)}），读不了登记表")
    env = dict(os.environ, SOPS_AGE_KEY_FILE=AGE_KEY)
    done = subprocess.run(
        [SOPS, "--config", SOPS_CONFIG, *args],
        input=stdin, text=True, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    if done.returncode != 0:
        raise Unavailable("sops 失败：" + done.stderr.strip())
    return done.stdout


def load():
    """登记表的全部条目，按登记名排序；文件不存在就是空表。"""
    if not os.path.exists(REGISTRY):
        if not os.path.exists(AGE_KEY):
            raise Unavailable(f"本机没有 age 私钥（{short(AGE_KEY)}），读不了登记表")
        return []
    return json.loads(sops("decrypt", "--input-type", "json", "--output-type", "json", REGISTRY))["repos"]


def save(entries):
    """整体重新加密后原子替换；空表不留文件（没有可加密的值）。"""
    if not entries:
        if os.path.exists(REGISTRY):
            os.remove(REGISTRY)
        return
    entries = sorted(entries, key=lambda e: e["name"].lower())
    cipher = sops(
        "encrypt", "--filename-override", REGISTRY, "--input-type", "json", "--output-type", "json", "/dev/stdin",
        stdin=json.dumps({"repos": entries}, ensure_ascii=False),
    )
    tmp = REGISTRY + ".tmp"
    with open(tmp, "w") as out:
        out.write(cipher)
    os.replace(tmp, REGISTRY)


def registered_path(entry):
    return os.path.join(BASE, entry["name"])


def worktrees(path):
    """开发仓的各工作区路径（不含 bare 仓本身）。"""
    _, listing = quiet(path, "worktree", "list", "--porcelain")
    found = []
    for block in listing.split("\n\n"):
        lines = block.splitlines()
        if lines and lines[0].startswith("worktree ") and "bare" not in lines:
            found.append(lines[0].removeprefix("worktree "))
    return found


def status_registered(fetch):
    """返回 git 命令是否都成功。"""
    try:
        entries = load()
    except Unavailable as why:
        print(f"\n登记表：本机不可用——{why}")
        return True
    ok = True
    for entry in entries:
        path = registered_path(entry)
        print(f"{entry['name']}  {short(path)}  [{KIND[entry['kind']]}]")
        if not os.path.exists(os.path.join(path, ".git")):
            print(f"  已登记，未 clone：infra repo ensure {entry['name']}")
            continue
        if fetch:
            fetched, _ = git(path, "fetch", "--quiet")
            if not fetched:
                print("  fetch 失败，下面的落后数来自上一次 fetch")
                ok = False
        if entry["kind"] == "read":
            print(describe(state(path)))
            continue
        trees = worktrees(path)
        if not trees:
            print("  还没有工作区：git worktree add <分支>")
        for tree in trees:
            print(describe(state(tree)))
    return ok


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
    ok = status_registered(fetch) and ok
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


def ensure_one(entry):
    path = registered_path(entry)
    print(f"{entry['name']}  {short(path)}  [{KIND[entry['kind']]}]")
    if os.path.exists(os.path.join(path, ".git")):
        print("  已就位")
        return True
    if os.path.exists(path) and os.listdir(path):
        print("  路径已存在但不是 git 仓，未改动")
        return False
    os.makedirs(BASE, exist_ok=True)
    if entry["kind"] == "read":
        cloned = subprocess.run(["git", "clone", entry["url"], path]).returncode == 0
        print("  已 clone" if cloned else "  clone 失败")
        return cloned
    if subprocess.run([CLONE, entry["url"], path]).returncode != 0:
        print("  clone 失败")
        return False
    # 默认分支的工作区建在 <名>/<默认分支>/，分支名里的 / 原样展开为子目录
    _, branch = quiet(path, "symbolic-ref", "--short", "-q", "HEAD")
    if not branch:
        print("  已 clone；远端没有默认分支，未建工作区")
        return True
    added = subprocess.run(["git", "worktree", "add", branch, branch], cwd=path).returncode == 0
    print(f"  已 clone，工作区在 {short(os.path.join(path, branch))}" if added else "  已 clone，但建工作区失败")
    return added


def ensure(args):
    if not args:
        os.execv(ENSURE, [ENSURE])
    entries = {e["name"]: e for e in load()}
    unknown = [name for name in args if name not in entries]
    if unknown:
        print(f"登记表里没有：{'、'.join(unknown)}（infra repo status 查看已登记的仓）", file=sys.stderr)
        return 1
    # 逐个都试，不因前一个失败而跳过后面的
    results = [ensure_one(entries[name]) for name in args]
    return 0 if all(results) else 1


def add(args):
    kinds = [a for a in args if a in ("--dev", "--read")]
    rest = [a for a in args if a not in ("--dev", "--read")]
    if len(kinds) != 1 or len(rest) != 2 or any(a.startswith("-") for a in rest):
        print("用法：infra repo add <登记名> <地址> --dev|--read", file=sys.stderr)
        return 2
    name, url = rest
    if not NAME.fullmatch(name):
        print("登记名只能用字母、数字与 . _ -，且不以符号开头（它同时是目录名）", file=sys.stderr)
        return 2
    if name.lower() in (r["name"].lower() for r in RESIDENTS):
        print(f"{name} 是常驻仓，不进登记表", file=sys.stderr)
        return 1
    entries = load()
    if name.lower() in (e["name"].lower() for e in entries):
        print(f"{name} 已登记；要改地址或种类，先 infra repo remove {name}", file=sys.stderr)
        return 1
    save(entries + [{"name": name, "url": url, "kind": kinds[0].removeprefix("--")}])
    print(f"已登记 {name}（{KIND[kinds[0].removeprefix('--')]}）。登记表在 {short(REGISTRY)}，未提交。")
    print(f"取到本机：infra repo ensure {name}")
    return 0


def remove(args):
    if len(args) != 1 or args[0].startswith("-"):
        print("用法：infra repo remove <登记名>", file=sys.stderr)
        return 2
    entries = load()
    kept = [e for e in entries if e["name"] != args[0]]
    if len(kept) == len(entries):
        print(f"登记表里没有 {args[0]}", file=sys.stderr)
        return 1
    save(kept)
    print(f"已从登记表删除 {args[0]}，未提交。本机已 clone 的目录没有动。")
    return 0


def main():
    # 与 git 自己的输出按时间顺序交错，而不是等缓冲区满
    sys.stdout.reconfigure(line_buffering=True)
    actions = {"status": status, "sync": sync, "ensure": ensure, "add": add, "remove": remove}
    if len(sys.argv) < 2 or sys.argv[1] not in actions:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    if any(a in ("-h", "--help") for a in sys.argv[2:]):
        print(__doc__.strip())
        return 0
    try:
        return actions[sys.argv[1]](sys.argv[2:])
    except Unavailable as why:
        print(f"infra repo {sys.argv[1]}：本机不可用——{why}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
