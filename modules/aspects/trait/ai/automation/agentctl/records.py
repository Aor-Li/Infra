"""任务材料在 jobs/<job>/，程序使用的 manifest、journal 和 Run 状态在 meta/<代号>/jobs/<job>/。"""
import subprocess
import time
from pathlib import Path

from . import generation, repos, store
from .context import Refused

DIR = ".infra-agent"


def agent_dir(root):
    return Path(root) / DIR


def job_dir(job):
    return agent_dir(job["root"]) / "jobs" / job["job"]


def manifest_path(job):
    return generation.meta(job) / "jobs" / job["job"] / "manifest.json"


def manifest(job):
    return store.read(manifest_path(job), {})


def journal(job, event, **data):
    store.append(
        manifest_path(job).with_name("journal.jsonl"),
        {"time": time.time(), "event": event, **data},
    )


def all_in_generation(job):
    return [m for path in sorted((generation.meta(job) / "jobs").glob("*/manifest.json"))
            if (m := store.read(path)) is not None]


def require_slot(job, host):
    for other in all_in_generation(job):
        if other["job"] != job.get("job") and other["access"] == "write" and other["status"] == "active":
            where = f"请到 {other['host']} 执行 " if other["host"] != host else "请先执行 "
            ident = other["job"]
            raise Refused(f"写 Job 名额由 {ident}（Role {other['role']}，主机 {other['host']}）持有。"
                          f"{where}infra agent pause {ident} 或 infra agent stop {ident}。")


def mark_write_overlap(job):
    """调用方持有代锁。在只读 Job 的有效期内记录与写 Job 的重叠。"""
    for other in all_in_generation(job):
        if other["access"] == "read" and other["status"] != "stopped" and not other.get("write_overlap"):
            other["write_overlap"] = True
            store.write(manifest_path(other), other)


def status(job):
    return job.get("status") if job.get("bare") else manifest(job).get("status")


def require_active(job):
    state = status(job)
    if state == "paused":
        raise Refused(f"Job {job['job']} 已暂停，请先执行 infra agent unpause {job['job']}。")
    if state != "active":
        raise Refused(f"Job {job['job']} 已停止，请重新执行 infra agent run。")


def ensure(job, access):
    """在代锁内初始化新 Job。jobs.new_id 已经独占创建材料目录。"""
    manifest_path(job).parent.mkdir()
    (manifest_path(job).parent / "runs").mkdir()
    (job_dir(job) / "runs").mkdir()
    (job_dir(job) / "runs/r1").mkdir()
    summary = {
        "job": job["job"], "host": job["host"], "root": job["root"],
        "harness": job["harness"], "role": job["role"], "session": job["session"],
        "generation": job["generation"], "status": "active", "access": access,
        "workdir": job["workdir"], "created": job["created"],
    }
    if access == "read":
        summary["review_start"] = repos.snapshot(job["root"])
        summary["write_overlap"] = any(
            other["access"] == "write" and other["status"] == "active" for other in all_in_generation(job)
        )
    store.write(manifest_path(job), summary)
    journal(job, "job-recorded")


def _git_exclude(root):
    p = subprocess.run(
        ["git", "-C", str(root), "rev-parse", "--git-path", "info/exclude"],
        capture_output=True, text=True,
    )
    if p.returncode != 0:
        return  # Root 不在 git 仓里
    exclude = (root / p.stdout.strip()).resolve()
    line = f"/{DIR}/"
    lines = exclude.read_text().splitlines() if exclude.exists() else []
    if line not in lines:
        exclude.parent.mkdir(parents=True, exist_ok=True)
        with open(exclude, "a") as f:
            f.write(line + "\n")
