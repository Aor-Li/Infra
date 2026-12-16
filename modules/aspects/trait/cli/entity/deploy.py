"""把一个 entity 部署到一台机器上；流程、三种送达方式与取舍见同目录的 entity.nix。

  deploy [<配置名>] [--yes] [--json]         在目标机器上运行流程（flake 应用的入口）
  deploy send <Infra 路径> <配置名> <ssh 目标> [--json]
                                             发起端：经 ssh 在目标上运行同一个流程
                                             （人的入口是 `infra entity deploy <配置名> <ssh 目标>`）

  --yes    不提问：省略配置名视为用法错误，switch 前不确认。
  --json   标准输出只有 JSON 行，每步一行 {"step","title","status","detail"}，status 为
           ok / failed / skipped；子进程的输出改走标准错误。隐含 --yes。

退出码：0 = 全部完成；1 = 某一步失败（该步的 detail 是原因，之后的步骤不再执行）；2 = 用法错误。
"""

import json
import os
import shlex
import subprocess
import sys

# 本程序所属的那份 Infra（store 路径）：用来在 clone 之前读实体声明
SELF = r'''@self@'''
INFRA_URL = r'''@infraUrl@'''
# 新机器还没 switch 过，没有 nix.conf：给本程序启动的 nix 注入同样的设置
NIX_CONFIG = r'''@nixConfig@'''
# nix run 用的 flake 引用前缀，后面接提交号
INFRA_FLAKE = r'''@infraFlake@'''

AGE_KEY = "~/.config/sops/age/keys.txt"
ENTITY_DIR = {"nixos": "hosts", "darwin": "hosts", "home": "homes"}

JSON = False
YES = False


class Failed(Exception):
    """一步失败；消息是给使用者看的原因。"""


def say(text=""):
    print(text, file=sys.stderr if JSON else sys.stdout, flush=True)


def report(number, title, status, detail):
    if JSON:
        print(json.dumps({"step": number, "title": title, "status": status, "detail": detail}, ensure_ascii=False), flush=True)
        return
    mark = {"ok": "✓", "failed": "✗", "skipped": "-"}[status]
    print(f"  {mark} {detail}" if detail else f"  {mark}", flush=True)


def run_steps(steps):
    """依次执行 (标题, 函数)；函数返回说明文字，或抛 Failed。返回退出码。"""
    for number, (title, step) in enumerate(steps, 1):
        say(f"[{number}/{len(steps)}] {title}")
        try:
            detail = step()
        except Failed as why:
            report(number, title, "failed", str(why))
            return 1
        report(number, title, "ok", detail or "")
    return 0


def nix_env():
    env = dict(os.environ)
    env.setdefault("NIX_CONFIG", NIX_CONFIG)
    return env


def call(argv, **kwargs):
    """运行并把输出交给使用者看；--json 时改走标准错误，保持标准输出只有 JSON 行。"""
    if JSON:
        kwargs.setdefault("stdout", sys.stderr)
    return subprocess.run(argv, **kwargs).returncode


def capture(argv, **kwargs):
    done = subprocess.run(argv, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, **kwargs)
    return done.returncode, done.stdout.strip(), done.stderr.strip()


def confirm(question):
    if YES:
        return True
    answer = input(f"{question} [y/N] ").strip().lower()
    return answer in ("y", "yes")


def nix_eval(flake, attr, apply=None):
    argv = ["nix", "eval", "--json", f"{flake}#{attr}"]
    if apply:
        argv += ["--apply", apply]
    code, out, err = capture(argv, env=nix_env())
    if code != 0:
        raise Failed(err.splitlines()[-1] if err else "nix eval 失败")
    return json.loads(out)


def is_repo(path):
    return os.path.exists(os.path.join(path, ".git"))


# ── 目标机器上的流程 ─────────────────────────────────────────────────────────────


class Flow:
    def __init__(self, name):
        self.name = name
        self.user = os.environ.get("USER") or os.path.basename(os.path.expanduser("~"))
        self.facts = None
        self.mine = None

    def choose(self):
        names = nix_eval(SELF, "entityFacts", "builtins.attrNames")
        if self.name is None:
            if YES:
                raise Failed("没有给配置名")
            for number, name in enumerate(names, 1):
                print(f"  {number}. {name}")
            answer = input("部署哪个配置？输入编号或名字：").strip()
            self.name = names[int(answer) - 1] if answer.isdigit() and 0 < int(answer) <= len(names) else answer
        if self.name not in names:
            raise Failed(f"这份 Infra 里没有 {self.name}（有：{'、'.join(names)}）。实体要先在别的机器上写好并推送")

    def prerequisites(self):
        if os.geteuid() == 0:
            raise Failed("不要以 root 运行；需要提权的步骤会自己调用 sudo")
        self.choose()
        self.facts = nix_eval(SELF, f'entityFacts."{self.name}"')
        kind = self.facts["kind"]
        if kind == "darwin" and sys.platform != "darwin":
            raise Failed(f"{self.name} 是 nix-darwin 配置，这台机器不是 macOS")
        if kind == "nixos" and not os.path.exists("/etc/NIXOS"):
            raise Failed(f"{self.name} 是 NixOS 配置，这台机器不是 NixOS（裸机装 NixOS 不在本流程范围内）")
        if self.user not in self.facts["users"]:
            raise Failed(f"{self.name} 没有声明用户 {self.user}（有：{'、'.join(self.facts['users'])}）")
        self.mine = self.facts["users"][self.user]
        key = os.path.expanduser(AGE_KEY)
        if not os.path.exists(key):
            raise Failed(f"缺 age 私钥 {AGE_KEY}：从已有的机器复制过来（它不进仓库）")
        return f"{self.name}（{kind}），用户 {self.user}"

    def home(self):
        declared = self.mine["home"]
        actual = os.path.expanduser("~")
        if os.path.realpath(declared) != os.path.realpath(actual):
            where = f"modules/aspects/entity/{ENTITY_DIR[self.facts['kind']]}/"
            raise Failed(
                f"home 目录不一致：实体声明 {declared}，这台机器是 {actual}。"
                f"在 {where} 下该实体的声明里写 homeDirectory = \"{actual}\"，提交并推送后重来；"
                "同一份 standalone 配置对应的节点 home 不同时，拆成不同实体"
            )
        return declared

    def clone(self):
        path = self.mine["infra"]
        if is_repo(path):
            return f"{path} 已存在，沿用（不拉取、不改动）"
        if os.path.exists(path) and os.listdir(path):
            raise Failed(f"{path} 已存在但不是 git 仓")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if call(["git", "clone", INFRA_URL, path]) != 0:
            raise Failed(f"clone {INFRA_URL} 失败")
        return f"已 clone 到 {path}"

    def switch(self):
        kind, infra = self.facts["kind"], self.mine["infra"]
        if not confirm(f"现在对 {self.name} 做首次 switch？"):
            raise Failed("已取消")
        env = nix_env()
        if kind != "home" and not sys.stdin.isatty() and capture(["sudo", "-n", "true"])[0] != 0:
            raise Failed("switch 需要 sudo 密码，而当前没有终端可以输入：在目标机器上直接运行本流程，或先配置免密 sudo")
        if kind == "nixos":
            argv = ["sudo", "--preserve-env=NIX_CONFIG", "nixos-rebuild", "switch", "--flake", f"{infra}#{self.name}"]
            if call(argv, env=env) != 0:
                raise Failed("nixos-rebuild switch 失败")
            return "nixos-rebuild switch 完成"
        # darwin 与 standalone home：先以普通用户构建出本仓锁定的那一版，再运行它自带的切换程序，
        # 不经 registry 去取一个未锁定的 nix-darwin / home-manager
        attr = (
            f"darwinConfigurations.{self.name}.system"
            if kind == "darwin"
            else f'homeConfigurations."{self.name}".activationPackage'
        )
        code, out, err = capture(["nix", "build", "--no-link", "--print-out-paths", f"{infra}#{attr}"], env=env, stdin=subprocess.DEVNULL)
        if code != 0:
            raise Failed("构建失败：" + (err.splitlines()[-1] if err else ""))
        built = out.splitlines()[-1]
        if kind == "darwin":
            argv = ["sudo", "--preserve-env=NIX_CONFIG", f"{built}/sw/bin/darwin-rebuild", "switch", "--flake", f"{infra}#{self.name}"]
        else:
            argv = [f"{built}/activate"]
        if call(argv, env=env) != 0:
            raise Failed("switch 失败")
        return "switch 完成"

    def residents(self):
        ensure = self.mine["ensure"]
        if ensure is None:
            return "本实体没有托管仓能力，跳过"
        if call([ensure]) != 0:
            raise Failed("有常驻仓没有就位，按上面的提示处理后运行 infra repo ensure")
        return "常驻仓已就位"

    def handover(self):
        todo = []
        for repo in self.mine["residents"]:
            if repo["name"] == "Notes" and repo["access"] == "rw":
                todo.append(f"在 Obsidian 里打开 vault {repo['path']} 并登录 Sync，确认开始同步")
            if repo["name"] == "Infra" and repo["access"] == "rw":
                todo.append("确认这台机器的 GitHub 密钥已登记（ssh -T git@github.com），然后把 Infra 的远端改成 ssh 地址："
                            f"git -C {repo['path']} remote set-url origin git@github.com:Aor-Li/Infra.git")
        todo.append("新开一个登录 shell，让会话变量生效")
        say("  只能由人完成的事：")
        for number, item in enumerate(todo, 1):
            say(f"    {number}. {item}")
        return "；".join(todo)

    def run(self):
        return run_steps([
            ("检查前提", self.prerequisites),
            ("比对 home 目录", self.home),
            ("取得 Infra", self.clone),
            ("首次 switch", self.switch),
            ("补齐常驻仓", self.residents),
            ("交接", self.handover),
        ])


# ── 发起端 ───────────────────────────────────────────────────────────────────────


class Send:
    def __init__(self, infra, name, target):
        self.infra, self.name, self.target = infra, name, target
        self.rev = None
        self.remote_code = 0

    def ssh(self, script, **kwargs):
        # 登录 shell：nix 的 PATH 是由 profile 脚本加上的
        return ["ssh", "-o", "BatchMode=yes", self.target, "bash -lc " + shlex.quote(script)], kwargs

    def local(self):
        code, dirty, _ = capture(["git", "-C", self.infra, "status", "--porcelain", "--untracked-files=no"])
        if code != 0:
            raise Failed(f"{self.infra} 不是 git 仓")
        if dirty:
            raise Failed(f"本地 Infra 有未提交的改动（{len(dirty.splitlines())} 个文件）：目标机器取的是远端，先提交并推送")
        code, ahead, _ = capture(["git", "-C", self.infra, "rev-list", "--count", "@{u}..HEAD"])
        if code != 0:
            raise Failed("当前分支没有上游分支")
        if ahead != "0":
            raise Failed(f"本地 Infra 有 {ahead} 个提交未推送")
        _, self.rev, _ = capture(["git", "-C", self.infra, "rev-parse", "HEAD"])
        return f"已提交并已推送（{self.rev[:7]}）"

    def reach(self):
        argv, _ = self.ssh("command -v nix >/dev/null")
        code, _, err = capture(argv, stdin=subprocess.DEVNULL)
        if code == 255:
            raise Failed(f"ssh 连不上 {self.target}：{err.splitlines()[-1] if err else ''}")
        if code != 0:
            raise Failed(f"{self.target} 上没有 nix：本流程不安装 nix，各平台装法不同，先装好再来")
        return f"{self.target} 可达，nix 已安装"

    def key(self):
        local = os.path.expanduser(AGE_KEY)
        if not os.path.exists(local):
            raise Failed(f"本机没有 age 私钥 {AGE_KEY}，没有东西可以复制")
        argv, _ = self.ssh(f"test -s {AGE_KEY}")
        if capture(argv, stdin=subprocess.DEVNULL)[0] == 0:
            return "目标上已有 age 私钥，未覆盖"
        argv, _ = self.ssh(f"umask 077 && mkdir -p $(dirname {AGE_KEY}) && cat > {AGE_KEY}")
        with open(local) as source:
            code, _, err = capture(argv, stdin=source)
        if code != 0:
            raise Failed("复制 age 私钥失败：" + err)
        return "已复制 age 私钥"

    def remote(self):
        command = " ".join([
            "export NIX_CONFIG=" + shlex.quote(NIX_CONFIG) + ";",
            "nix run", shlex.quote(f"{INFRA_FLAKE}/{self.rev}#deploy"), "--", shlex.quote(self.name), "--json",
        ])
        argv, _ = self.ssh(command)
        child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True)
        failed = None
        for line in child.stdout:
            try:
                event = json.loads(line)
            except ValueError:
                say(line.rstrip())
                continue
            if JSON:
                print(json.dumps({"remote": event}, ensure_ascii=False), flush=True)
            else:
                mark = {"ok": "✓", "failed": "✗", "skipped": "-"}.get(event["status"], "?")
                print(f"    目标 [{event['step']}] {event['title']}  {mark} {event['detail']}", flush=True)
            if event["status"] == "failed":
                failed = event
        code = child.wait()
        if failed is not None:
            raise Failed(f"目标上第 {failed['step']} 步「{failed['title']}」失败：{failed['detail']}")
        if code != 0:
            raise Failed(f"目标上的流程以退出码 {code} 结束，见上面的输出")
        return "目标上的流程全部完成"

    def run(self):
        return run_steps([
            ("检查本地 Infra", self.local),
            ("检查目标机器", self.reach),
            ("复制 age 私钥", self.key),
            ("在目标上运行流程", self.remote),
        ])


def main():
    global JSON, YES
    args = sys.argv[1:]
    if any(a in ("-h", "--help") for a in args):
        print(__doc__.strip())
        return 0
    flags = [a for a in args if a.startswith("--")]
    rest = [a for a in args if not a.startswith("--")]
    if any(f not in ("--yes", "--json") for f in flags):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    JSON = "--json" in flags
    YES = JSON or "--yes" in flags
    if rest[:1] == ["send"]:
        if len(rest) != 4:
            print("用法：infra entity deploy <配置名> <ssh 目标> [--json]", file=sys.stderr)
            return 2
        return Send(*rest[1:]).run()
    if len(rest) > 1 or (YES and not rest):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    try:
        return Flow(rest[0] if rest else None).run()
    except (KeyboardInterrupt, EOFError):
        say("\n已中断")
        return 1


if __name__ == "__main__":
    sys.exit(main())
