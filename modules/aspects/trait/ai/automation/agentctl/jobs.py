"""本机的 Job 登记：<状态目录>/host/<主机名>/jobs/<job>.json。

  状态目录  ~/.infra/agent 可以被几台主机、宿主机与容器共用（软链到共享盘），程序不假设它是本机私有的。
            分两层，什么归本机由程序决定，用户整个软链 ~/.infra 即可：
              host/<主机名>/  只对这台主机有意义的：进程登记（进程号、pane、Rex 的对象）、GC root、具名账号
                              的默认 HOME（集群实体可指定共享账号目录，Codex 的 SQLite 数据库在各节点本地）、harness hook
                              的固定入口（指向本机 store 的链接，如 ../../harness/codex/codex.nix 的
                              codex-run-hook）。容器的主机名带后缀，自然是另一个目录
              外层            可以共用的：Root 登记处和它的锁、Job 占号、Job 在哪个 Root 和哪一代的定位记录。
                              不同协议的程序会同时用它做嵌套检查和占号，所以要跨协议稳定
            存活只核对本机目录里的进程，先判归属主机再探测。list 列出各 Job 的归属；
            别的主机上的 show 不写任何东西，wait 被拒绝，resume 不探测本机同号的进程
            和 pane。容器里能回报，但不对账宿主机的进程：Job 归哪台宿主机，和眼下能不能核实它的进程是两回事。
            激活时 agentStateMove 按登记的主机搬迁旧 Job，先重新固定 GC root，再移走旧链接。具名账号搬入
            本机账号目录或实体指定的 sharedAccounts；目标已存在时保留原目录，跨文件系统复制成功才发布。
            codexRunHook 在本机 host/<主机名>/ 下建立固定入口，首次建立时提示到各账号的 /hooks 审核。
            程序不为集群另做设计：要几台主机协同，就把代码仓和 ~/.infra 放到共享盘、软链回各自的 HOME。
            ../automation.nix 的 settings 声明 sharedPaths（共享盘的路径列表，默认为空），集群机器在实体声明里填上；
            run 时 Root 在这些路径之下、状态目录的真实路径却不在，就提示把 ~/.infra 放到共享盘，只提示，
            不拦启动。路径都先取真实路径、按目录边界比较；它只能指出明显的配置差异，证明不了两台主机真的
            共用同一个挂载。
  Job 编号  j 加 24 位随机十六进制数。在状态目录外层独占创建占号文件，永不删除，再避开 Root 下
            已有的材料目录。Rex 的恢复命令和受管环境里的编号因此不会指向别的执行：找不到的目标直接失效，
            不退回按当前目录或 current 去找。恢复命令仍只带一个目标参数，Rex 的信任规则不用改。

Job 归属于启动它的主机。list 标出归属；show 只读查看；wait、resume、pause、unpause、spawn、send、stop、close、attach
在别的主机上拒绝。归属校验先于 pid 和 pane 的存活探测。

Job 存活期间为它用到的 store 产物持有 GC root，stop 时删除：root 的是 harness 表，Role 的设置、提示词、
插件和 hook 程序都在它的闭包里；每次启动或接回 Run 时把当时的那张表加进去。启动和 resume 一律用当前
generation 重新渲染 Role（harness 表不随环境传给 Run）；Job 登记里的旧路径只供排查。已经在
运行的 Run 继续用启动时的版本。
"""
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
