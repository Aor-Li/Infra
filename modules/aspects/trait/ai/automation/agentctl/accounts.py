"""账号：一个 Run 以谁的订阅运行。程序不认识任何具体的 harness，只按 harness 表里账号条目的字段办事。

不给账号时用 harness 的默认登录（用户日常用的那一个），程序什么都不做。具名账号的条目：
  harness    这个账号属于哪个 harness；带账号启动的 Run 用的就是它
  about      给人看的说明
  secrets    {环境变量: 文件}，启动时读文件内容放进 harness 的环境。文件由 sops 解密到运行时目录，
             程序只保存路径，内容不进记录、日志和输出
  env        {环境变量: 值}，原样放进 harness 的环境；值里的 {home} 换成账号目录
  home       这个账号有自己的登录状态，放在账号目录 <状态目录>/accounts/<名字>/：
               share   harness 默认配置目录里要共用的条目，在账号目录里逐个链接过去（配置、规则、hook、
                       skill 是共用的，登录状态和会话是账号自己的）
               base    harness 默认的配置目录
               proof   账号目录里存在这个文件就算登录过
  login      登录这个账号的命令，在账号的环境里执行（`infra agent login <账号>`）
  launcher   代替 harness 可执行文件的命令，{cwd} 换成启动目录；harness 的其余参数接在它后面。
             {commandPrefix} 在目标环境展开成启动前缀。旧启动器沿用宿主机侧前缀。
             用于在别处（容器）运行的账号。这样的 Run 不激活开发环境
  requires   这些路径都存在，账号在本机才可用
  note       接在 Delegated Run 初始输入后面的一句话，说明运行环境有什么不同
  main       false 表示不能用来启动 Main Run
  access     允许的 Role 权限（read / write）；缺省两种都行

账号目录可由集群节点共享；{local_state} 是每台主机、每个账号独立的运行状态目录。它和默认登录是两次独立的登录，互不影响。
"""
import os
from pathlib import Path

from .context import Refused


def entry(catalog, name):
    try:
        return catalog.get("accounts", {})[name]
    except KeyError:
        known = "、".join(sorted(catalog.get("accounts", {}))) or "无"
        raise Refused(f"没有名为 {name} 的账号。可用的：{known}。用 infra agent accounts 查看。")


def home_dir(ctx, name):
    return ctx.account_root / name


def check(catalog, name, *, access=None, main=False):
    """这个账号能不能用来启动这样一个 Run。返回账号条目；不带账号返回 None。"""
    if name is None:
        return None
    acct = entry(catalog, name)
    if main and acct.get("main") is False:
        raise Refused(f"账号 {name} 不能用来启动 Main Run：{acct.get('about', '只能用于 Delegated Run')}")
    allowed = acct.get("access")
    if access and allowed and access not in allowed:
        raise Refused(f"账号 {name} 只能运行 {'、'.join(allowed)} 权限的 Role，这个 Role 是 {access}。")
    return acct


def _link_shared(home, spec):
    """账号目录里共用的条目链接到默认配置目录。默认目录里没有的条目不建，已有的东西不动。"""
    base = Path(spec["base"]).expanduser()
    for item in spec.get("share", []):
        link, target = home / item, base / item
        if link.is_symlink() and os.readlink(link) != str(target):
            link.unlink()
        if not link.is_symlink() and not link.exists() and target.exists():
            try:
                link.symlink_to(target)
            except FileExistsError:
                if not link.is_symlink() or os.readlink(link) != str(target):
                    raise


def state(ctx, name, acct):
    """这个账号现在能不能用：（能否，说明）。"""
    for var, path in (acct.get("secrets") or {}).items():
        try:
            if not Path(path).read_text().strip():
                return False, f"凭据文件是空的：{path}"
        except OSError:
            return False, f"凭据文件不存在或读不了：{path}（sops 没有解密到本机？）"
    spec = acct.get("home")
    if spec and spec.get("proof") and not (home_dir(ctx, name) / spec["proof"]).exists():
        return False, f"还没有登录：执行 infra agent login {name}"
    for path in acct.get("requires") or []:
        if not os.path.exists(path):
            return False, f"本机没有 {path}"
    return True, "可用"


def environment(ctx, name, acct, ready=True):
    """启动 harness 时加进环境的变量。会建立账号目录并更新其中的链接。
    ready=False 用于登录：这时登录状态还不存在，不检查。"""
    if acct is None:
        return {}
    if ready:
        ok, why = state(ctx, name, acct)
        if not ok:
            raise Refused(f"账号 {name} 不可用：{why}")
    home = home_dir(ctx, name)
    if acct.get("home"):
        home.mkdir(parents=True, exist_ok=True)
        home.chmod(0o700)
        _link_shared(home, acct["home"])
    env = {k: v.format(home=home, local_state=ctx.account_local / name) for k, v in (acct.get("env") or {}).items()}
    for var, path in (acct.get("secrets") or {}).items():
        try:
            env[var] = Path(path).read_text().strip()
        except OSError:
            if ready:
                raise
    return env


def wrap(acct, argv, cwd, prefix=()):
    """有启动器的账号：用启动器代替 harness 的可执行文件。"""
    launcher = (acct or {}).get("launcher")
    if not launcher:
        return argv
    command = [] if "{commandPrefix}" in launcher else list(prefix)
    for part in launcher:
        if part == "{commandPrefix}":
            command.extend(prefix)
        else:
            command.append(part.format(cwd=cwd))
    return command + argv[1:]
