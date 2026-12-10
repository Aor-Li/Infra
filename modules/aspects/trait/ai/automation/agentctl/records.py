"""Root 下的记录：<Root>/.infra-agent/。第一次 begin 或 spawn 时才创建。

  .infra-agent/task.json                 Task 锁，该 Root 下所有 Job 共用
  .infra-agent/<job>/state/manifest.json 这个 Job 的身份和 Task 历史
  .infra-agent/<job>/state/journal.jsonl 只追加的事件
"""
import subprocess
import time
from pathlib import Path

from . import jobs, store
from .context import Refused

DIR = ".infra-agent"


def agent_dir(root):
    return Path(root) / DIR


def job_dir(job):
    return agent_dir(job["root"]) / job["job"]


def manifest_path(job):
    return job_dir(job) / "state" / "manifest.json"


def manifest(job):
    return store.read(manifest_path(job), {})


def journal(job, event, **data):
    store.append(
        job_dir(job) / "state" / "journal.jsonl",
        {"time": time.time(), "event": event, **data},
    )


def ensure(ctx, job):
    """在 Root 下建立这个 Job 的记录目录，并让 git 忽略 .infra-agent/。"""
    if manifest_path(job).exists():
        return
    _refuse_nesting(ctx, Path(job["root"]))
    store.write(manifest_path(job), {
        "job": job["job"], "host": job["host"], "root": job["root"],
        "harness": job["harness"], "role": job["role"], "session": job["session"],
        "tasks": [],
    })
    _git_exclude(Path(job["root"]))
    journal(job, "job-recorded")


def _refuse_nesting(ctx, root):
    """Root 之间不允许嵌套。向上看祖先目录；向下只能靠本机登记过的 Root 列表。"""
    for parent in root.parents:
        if agent_dir(parent).is_dir():
            raise Refused(
                f"{root} 处在另一个 Root 之内：{parent}。"
                f"请到 {parent} 启动，或者换一个不在它下面的目录。"
            )
    for other in jobs.all_local(ctx):
        inner = Path(other["root"])
        if root in inner.parents and agent_dir(inner).is_dir():
            raise Refused(
                f"{root} 之下已经有一个 Root：{inner}。"
                f"请到 {inner} 启动，或者先结束那里的 Job 并移走它的 {DIR}/。"
            )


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
