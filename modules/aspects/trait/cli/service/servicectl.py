# `infra service` 背后的程序，不在 PATH 上。动作见同目录 service.nix；@services@ 由它在构建时换成本机
# 登记的服务表（trait/service/sync/sync.nix 的 aor.control.service）。
import json
import os
import subprocess
import sys

SERVICES = json.loads(r"""@services@""")


def systemctl(*args, capture=False):
    return subprocess.run(["systemctl", "--user", *args], capture_output=capture, text=True)


def units(svc):
    return [u for u in (svc["timer"], svc["unit"]) if u]


def show(unit, prop):
    return systemctl("show", unit, "-p", prop, "--value", capture=True).stdout.strip()


def status(name):
    svc = SERVICES[name]
    # 定时触发的服务看定时器，一直运行的服务看它自己
    lead = svc["timer"] or svc["unit"]
    if os.path.exists(svc["pauseFile"]):
        state = f"已暂停（infra service start {name} 恢复）"
    elif systemctl("is-active", "--quiet", lead).returncode == 0:
        state = "运行中"
    else:
        state = f"没有在运行（infra service start {name} 启动；起不来时看 infra service log {name}）"
    print(f"{name}：{svc['about']}")
    print(f"  状态：{state}")
    if svc["timer"]:
        result = show(svc["unit"], "Result")
        print(f"  最近一轮：{'成功' if result == 'success' else result or '未知'}")
        print(f"  上次触发：{show(svc['timer'], 'LastTriggerUSec') or '还没有'}")
        print(f"  下次触发：{show(svc['timer'], 'NextElapseUSecRealtime') or '无'}")
    else:
        print(f"  启动于：{show(svc['unit'], 'ActiveEnterTimestamp') or '—'}")
    log = subprocess.run(
        ["journalctl", "--user", "-u", svc["unit"], "-n", "8", "--no-pager", "-o", "cat"],
        capture_output=True,
        text=True,
    ).stdout.strip()
    if log:
        print("  最近的输出：")
        for line in log.splitlines():
            print("    " + line)


def main():
    action, args = sys.argv[1], sys.argv[2:]
    known = "、".join(SERVICES)
    if action == "status" and not args:
        for name in SERVICES:
            status(name)
        return
    if not args:
        sys.exit(f"infra service {action}：需要服务名，本机有：{known}")
    name, rest = args[0], args[1:]
    if name not in SERVICES:
        sys.exit(f"infra service：没有名为 {name} 的服务，本机有：{known}")
    svc = SERVICES[name]
    if action == "status":
        status(name)
    elif action == "start":
        if os.path.exists(svc["pauseFile"]):
            os.remove(svc["pauseFile"])
        sys.exit(systemctl("start", svc["timer"] or svc["unit"]).returncode)
    elif action == "stop":
        os.makedirs(os.path.dirname(svc["pauseFile"]), exist_ok=True)
        open(svc["pauseFile"], "w").close()
        sys.exit(systemctl("stop", *units(svc)).returncode)
    elif action == "run":
        if not svc["run"]:
            sys.exit(f"infra service：{name} 是一直运行的服务，不支持前台试跑")
        os.execv(svc["run"], [svc["run"], *rest])
    elif action == "log":
        os.execvp("journalctl", ["journalctl", "--user", "-u", svc["unit"], *(rest or ["-n", "50", "--no-pager"])])
    elif action == "confirm":
        if not svc["confirm"]:
            sys.exit(f"infra service：{name} 没有需要确认的动作")
        os.execv(svc["confirm"][0], svc["confirm"])
    else:
        sys.exit(f"infra service：未知动作 {action}")


if __name__ == "__main__":
    main()
