"""本机的 Job 登记：<状态目录>/jobs/<job>.json。run 只写这里，不碰 Root。"""
import os
import secrets
import time
from pathlib import Path

from . import store


def path(ctx, job):
    return ctx.state / "jobs" / f"{job}.json"


def load(ctx, job):
    return store.read(path(ctx, job))


def save(ctx, record):
    store.write(path(ctx, record["job"]), record)


def all_local(ctx):
    d = ctx.state / "jobs"
    records = [store.read(p) for p in sorted(d.glob("*.json"))] if d.exists() else []
    return sorted(records, key=lambda r: r["created"])


def new_id(ctx):
    while True:
        job = "j" + secrets.token_hex(2)
        if not path(ctx, job).exists():
            return job


def create(ctx, *, root, harness, role, delegates, session):
    record = {
        "job": new_id(ctx),
        "root": str(root),
        "host": ctx.host,
        "harness": harness,
        "role": role,
        "delegates": delegates,
        "session": session,
        "status": "active",
        "devenv": "未记录",  # 启动 Main Run 时由 exec_main 填上
        "created": time.time(),
    }
    save(ctx, record)
    return record


def find_root(cwd):
    """cwd 或它的祖先里带记录目录的那个 Root。"""
    for d in (cwd, *cwd.parents):
        if (d / ".infra-agent").is_dir():
            return d
    return None


def from_root(root, job):
    """别的主机启动的 Job：本机没有登记，从 Root 下的记录读它的身份。"""
    m = store.read(root / ".infra-agent" / job / "state" / "manifest.json")
    if m is None:
        return None
    return {**m, "delegates": [], "status": "remote"}


def _started(pid):
    """进程的启动时刻（/proc 里的第 22 个字段），用来区分被复用的 pid。"""
    try:
        stat = Path(f"/proc/{pid}/stat").read_text()
    except OSError:
        return None
    return stat.rsplit(")", 1)[1].split()[19]


def mark_main(ctx, record):
    """记下 Main Run 的进程。exec 不换 pid，所以在 exec 之前记当前进程即可。"""
    pid = os.getpid()
    record["main"] = {"pid": pid, "started": _started(pid)}
    save(ctx, record)


def main_alive(record):
    main = record.get("main")
    started = main and _started(main["pid"])
    return bool(started) and started == main["started"]
