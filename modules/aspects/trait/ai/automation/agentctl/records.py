"""任务材料在 jobs/<job>/，程序使用的 manifest、journal 和 Run 状态在 meta/<代号>/jobs/<job>/。"""
import subprocess
import time
from pathlib import Path

from . import generation, store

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


def ensure(ctx, job):
    """在代锁内初始化新 Job。jobs.new_id 已经独占创建材料目录。"""
    manifest_path(job).parent.mkdir()
    (manifest_path(job).parent / "runs").mkdir()
    (job_dir(job) / "runs").mkdir()
    (job_dir(job) / "runs/r1").mkdir()
    store.write(manifest_path(job), {
        "job": job["job"], "host": job["host"], "root": job["root"],
        "harness": job["harness"], "role": job["role"], "session": job["session"],
        "generation": job["generation"], "tasks": [],
    })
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
