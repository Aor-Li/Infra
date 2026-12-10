"""Task 锁：一个 Root 同时只有一个进行中的 Task。"""
import time

from . import records, store
from .context import Refused


def lock_path(root):
    return records.agent_dir(root) / "task.json"


def begin(ctx, job, playbook):
    records.ensure(ctx, job)
    with store.locked(records.agent_dir(job["root"])):
        held = store.read(lock_path(job["root"]))
        if held:
            raise Refused(
                f"这个 Root 已有进行中的 Task：{held['playbook']}（Job {held['job']}，"
                f"主机 {held['host']}）。先在那个 Job 里 finish，或由用户执行 infra agent unlock。"
            )
        task = {"job": job["job"], "host": job["host"], "playbook": playbook,
                "status": "active", "started": time.time()}
        store.write(lock_path(job["root"]), task)
        m = records.manifest(job)
        m["tasks"].append(task)
        store.write(records.manifest_path(job), m)
    records.journal(job, "task-begun", playbook=playbook)


def current(job):
    tasks = records.manifest(job).get("tasks", [])
    return tasks[-1] if tasks else None


def finish(ctx, job, abandon=False):
    root = job["root"]
    with store.locked(records.agent_dir(root)):
        held = store.read(lock_path(root))
        if not held or held["job"] != job["job"]:
            raise Refused("这个 Job 没有进行中的 Task。先用 infra agent begin <playbook 名字> 登记。")
        m = records.manifest(job)
        m["tasks"][-1].update(
            status="abandoned" if abandon else "finished", ended=time.time()
        )
        store.write(records.manifest_path(job), m)
        lock_path(root).unlink()
    records.journal(job, "task-ended", status=m["tasks"][-1]["status"])
    return m["tasks"][-1]


def release(job, status="abandoned"):
    """Job 停止时放掉它持有的 Task 锁。调用者要持有 Root 的锁。"""
    held = store.read(lock_path(job["root"]))
    if held and held["job"] == job["job"]:
        m = records.manifest(job)
        m["tasks"][-1].update(status=status, ended=time.time())
        store.write(records.manifest_path(job), m)
        lock_path(job["root"]).unlink()
