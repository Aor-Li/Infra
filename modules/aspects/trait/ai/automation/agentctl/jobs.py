"""本机的 Job 登记：<状态目录>/host/<主机名>/jobs/<job>.json。"""
import os
import secrets
import shutil
import subprocess
import sys
import time
from pathlib import Path

from . import generation, records, store
from .context import Refused


def path(ctx, job):
    return ctx.host_state / "jobs" / f"{job}.json"


def load(ctx, job):
    return store.read(path(ctx, job))


def save(ctx, record):
    store.write(path(ctx, record["job"]), record)


def all_local(ctx):
    d = ctx.host_state / "jobs"
    records = [store.read(p) for p in sorted(d.glob("*.json"))] if d.exists() else []
    return sorted(records, key=lambda r: r["created"])


def new_id(ctx, root, reserve_materials=False):
    reserved = ctx.state / "ids"
    reserved.mkdir(parents=True, exist_ok=True)
    materials = Path(root) / ".infra-agent" / "jobs"
    while True:
        job = "j" + secrets.token_hex(12)
        if (materials / job).exists():
            continue
        try:
            (reserved / job).touch(exist_ok=False)
        except FileExistsError:
            continue
        if reserve_materials:
            try:
                (materials / job).mkdir()
            except FileExistsError:
                continue
        return job


def create(ctx, *, root, harness, role, delegates, session, account=None, token=None, workdir=None):
    record = {
        "job": new_id(ctx, root, reserve_materials=token is not None),
        "generation": token, "bare": role is None,
        "build": ctx.environ.get("INFRA_AGENT_BUILD"),
        "root": str(root),
        "host": ctx.host,
        "harness": harness,
        "account": account,
        "role": role,
        "delegates": delegates,
        "session": session,
        "devenv": "未记录",  # 启动 Main Run 时由 exec_main 填上
        "created": time.time(),
    }
    if token is None:
        record["status"] = "active"
    record["workdir"] = str(workdir or root)
    path(ctx, record["job"]).parent.mkdir(parents=True, exist_ok=True)
    if token:
        locations = ctx.state / "locations"
        locations.mkdir(exist_ok=True)
        store.write(locations / (record["job"] + ".json"),
                    {k: record[k] for k in ("job", "root", "host", "generation")})
    save(ctx, record)
    return record


def find_root(cwd):
    """cwd 或它的祖先里带记录目录的那个 Root。"""
    for d in (cwd, *cwd.parents):
        if (d / ".infra-agent").is_dir():
            return d
    return None


def locate(ctx, job):
    info = store.read(ctx.state / "locations" / f"{job}.json")
    if info:
        return {**info, "status": "remote", "role": None, "delegates": []}


def from_root(root, job):
    """别的主机启动的 Job：本机没有登记，从 Root 下的记录读它的身份。"""
    current = generation.current(root)
    if not current or current["protocol"] != generation.PROTOCOL:
        return None
    m = records.manifest({"root": root, "job": job, **current})
    if m:
        return {**m, "delegates": []}


def gcroots(ctx, job):
    return ctx.host_state / "gcroots" / job["job"]


def hold(ctx, job):
    """为这个 Job 此刻用到的 store 产物持有 GC root：harness 表引用了 Role 的设置、提示词、插件和 hook
    程序，root 住它就 root 住了整个闭包。每次启动或接回 Run 时调用，stop 时由 release 删除。
    不在 store 里（测试、验收用的表）就不需要；失败只提示，不拦启动。"""
    path = Path(os.path.realpath(ctx.environ.get("INFRA_AGENT_CATALOG", "")))
    store_dir = Path(ctx.environ.get("NIX_STORE_DIR") or "/nix/store")
    if store_dir not in path.parents:
        return None
    link = gcroots(ctx, job) / path.name
    if not link.is_symlink():
        link.parent.mkdir(parents=True, exist_ok=True)
        try:
            p = subprocess.run(["nix-store", "--add-root", str(link), "--realise", str(path)],
                               capture_output=True, text=True)
            failed = p.returncode != 0 and p.stderr.strip()
        except OSError as e:
            failed = str(e)
        if failed:
            print(f"提示：没能为 {path} 建立 GC root，nix 垃圾回收可能删掉运行中的 Run 用到的文件：{failed}",
                  file=sys.stderr)
            return None
    return str(path)


def release(ctx, job):
    shutil.rmtree(gcroots(ctx, job), ignore_errors=True)


def _started(pid):
    """进程的启动时刻（/proc 里的第 22 个字段），用来区分被复用的 pid。"""
    if sys.platform == "darwin":
        result = subprocess.run(["ps", "-p", str(pid), "-o", "lstart="], text=True,
                                capture_output=True, env={**os.environ, "LC_ALL": "C"})
        return result.stdout.strip() or None
    try:
        stat = Path(f"/proc/{pid}/stat").read_text()
    except OSError:
        return None
    return stat.rsplit(")", 1)[1].split()[19]


def this_process(ctx):
    """当前进程，连同它所在的 pane。exec 不换 pid，所以在 exec 成 harness 之前记下即可。"""
    pid = os.getpid()
    return {"pid": pid, "started": _started(pid), "block": ctx.environ.get("REX_BLOCK")}


def process_alive(proc):
    started = proc and _started(proc["pid"])
    return bool(started) and started == proc["started"]


def mark_main(ctx, record):
    with store.locked(path(ctx, record["job"]).parent):
        latest = load(ctx, record["job"])
        if not latest or latest.get("status") == "stopped":
            raise Refused(f"Job {record['job']} 已停止或本机登记已清除。")
        if main_alive(latest):
            raise Refused(f"Job {record['job']} 的 Main Run 还在运行，不能启动第二份。")
        record["main"] = this_process(ctx)
        record["session"] = latest["session"]
        save(ctx, record)


def main_alive(record):
    return process_alive(record.get("main"))
