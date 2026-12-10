"""按「harness + Role」查表拼出启动命令。程序不认识任何具体的 harness。"""
from .context import Refused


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
