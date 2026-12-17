"""Root 中跨协议稳定的 current 与 lock。其余控制数据按启动时捕获的代号定位。"""
import time
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

from . import store
from .context import Refused

PROTOCOL = 3


def current(root):
    return store.read(Path(root) / ".infra-agent/current")


def describe(record):
    if not record:
        return "找不到 current"
    created = datetime.fromtimestamp(record["created"], timezone.utc).isoformat(timespec="seconds")
    return f"代号 {record['generation']}，协议 {record['protocol']}，由 {record['host']} 于 {created} 建立"


def meta(job):
    return Path(job["root"]) / ".infra-agent/meta" / job["generation"]


def replace(root, host):
    """调用方持有跨协议锁。发布 current 之前，新代已经完整，旧代始终保留。"""
    base = Path(root) / ".infra-agent"
    parent = base / "meta"
    parent.mkdir(exist_ok=True)
    while True:
        token = uuid.uuid4().hex
        directory = parent / token
        try:
            directory.mkdir()
            break
        except FileExistsError:
            continue
    for name in ("jobs", "occupancy"):
        (directory / name).mkdir()
    (directory / "lock").touch(exist_ok=False)
    (base / "jobs").mkdir(exist_ok=True)
    record = {"generation": token, "protocol": PROTOCOL, "host": host, "created": time.time()}
    store.write(base / "current", record)
    return record


def first(root, host, force=False):
    base = Path(root) / ".infra-agent"
    with store.locked(base, "lock"):
        record = current(root)
        if record is None:
            reservations = [p for p in [base / "task.json", *(base / "occupancy").glob("*.json")] if p.is_file()]
            if reservations and not force:
                owners = []
                for path in reservations:
                    old = store.read(path)
                    owners.append(f"{path.name}：Job {old.get('job')}，主机 {old.get('host')}")
                raise Refused("发现第 5 片的登记：" + "；".join(owners)
                              + "。新程序的 stop 只清本机登记。请核实旧进程都已退出、共用 Root 的主机"
                                "均已 switch，再用 run --force 建立第一代。")
            record = replace(root, host)
        if record["protocol"] != PROTOCOL:
            raise Refused(f"Root {root} 的协议编号是 {record['protocol']}，请先执行 infra agent reset。")
        return record["generation"]


def status(job):
    if job.get("bare"):
        return "bare", None
    if not job.get("generation"):
        return "legacy", None
    record = current(job["root"])
    if not record:
        return "unavailable", None
    if record["generation"] != job["generation"]:
        return "obsolete", record
    if record["protocol"] != PROTOCOL:
        return "incompatible", record
    return "current", record


def check(job):
    state, _ = status(job)
    if state == "unavailable":
        raise Refused("无法读取 Root 的 current，请确认工作区的挂载。")
    if state in ("obsolete", "legacy"):
        raise Refused("这个 Job 属于已经失效的一代。")
    if state == "incompatible":
        raise Refused("这一代的协议与程序不兼容，请执行 infra agent reset。")


@contextmanager
def locked(job, *, shared=False):
    check(job)
    with store.locked(meta(job), "lock", shared=shared):
        check(job)
        yield
