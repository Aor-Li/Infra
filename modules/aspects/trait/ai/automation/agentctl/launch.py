"""按「harness + Role」查表拼出启动命令。程序不认识任何具体的 harness。"""
import subprocess

from .context import Refused

NOT_BOUND = 3


def harness_entry(catalog, harness=None):
    name = harness or catalog["default_harness"]
    try:
        return name, catalog["harnesses"][name]
    except KeyError:
        raise Refused(f"harness 表里没有 {name}")


def role_entry(entry, role):
    if role is None:
        return {"access": "write", "delegates": [], "cwd": "workdir", **entry["bare"]}
    try:
        return entry["roles"][role]
    except KeyError:
        known = "、".join(sorted(entry["roles"]))
        raise Refused(f"没有名为 {role} 的 Role。可用的：{known}")


def command(entry, role, *, session, resume=False, prompt=None, **places):
    """拼命令：可执行文件、会话参数、Playbook 插件（只给有委派权的 Role）、Role 的其余参数。"""
    spec = role_entry(entry, role)
    template = spec["argv"]
    places = {"session": session, "prompt": prompt or "", **places}
    fill = lambda parts: [p.format(**places) for p in parts]
    head = fill(entry["session"]["resume" if resume else "new"])
    if spec["delegates"]:
        head += entry.get("plugin", [])
    rest = [p for p in template[1:] if prompt is not None or "{prompt}" not in p]
    if rest and rest[-1] == "--":  # 没有初始输入时，不留下悬空的分隔符
        rest.pop()
    return [template[0], *head, *fill(rest)]


def activation(ctx, workdir, inherited=False):
    """Workdir 上已有的 Project 绑定怎么激活。返回（记进记录的说明，加在启动命令前面的前缀）。

    程序不认识 devenv，只认识调用者传入的激活程序和它的约定：
      <程序> --check <目录>        0 表示有绑定且环境可用，3 表示没有绑定，其它表示有绑定但激活失败
      <程序> <目录> -- <命令…>     在该目录的环境里、当前目录下执行命令
    不重新绑定；有绑定而激活失败时拒绝，不退回到没有环境的启动。
    inherited：Main Run 由用户的 shell 启动，shell 里已经激活时直接沿用。
    """
    if inherited and ctx.environ.get("DEVENV_ROOT"):
        return "沿用启动时 shell 里已激活的环境", []
    if not ctx.activate:
        return "未激活：本机没有 Env", []
    p = subprocess.run([ctx.activate, "--check", str(workdir)], capture_output=True, text=True)
    if p.returncode == NOT_BOUND:
        return "未激活：Workdir 没有绑定 Project", []
    if p.returncode != 0:
        tail = "\n".join((p.stderr or p.stdout).strip().splitlines()[-15:])
        raise Refused(
            f"{workdir} 绑定了 Project，但开发环境激活失败，没有启动 Run。先在该目录修好环境"
            f"（进入目录看 devenv 的报错），再重试。\n{tail}"
        )
    return "已激活", [ctx.activate, str(workdir), "--"]
