"""跨协议的 Root 登记处。登记处的锁只用于读改登记表，建目录放在锁外。

带 Role 的 run 在 git 仓里取 git rev-parse --show-toplevel 为 Root，保留启动目录作为 Main Run 的 Workdir 和激活目录；只读 Role 启动和接回时使用自己的 Run 目录。submodule 取自己的检出顶层；git 公共目录和 bare 仓顶层拒绝启动，并列出 worktree。
在仓外，启动目录本身就是 Root。run 登记 Root、建立本代 meta 和 Job 材料目录（含 runs/r1/），并写入
.git/info/exclude。--bare 只登记本机 Job，在别的 Root 内启动时给出提示。

嵌套：Root 之间按目录禁止嵌套——harness 的沙箱按目录放开，外层的写 Job 物理上写得到内层的
文件，git 上两者是否相关不改变这一点。向上找祖先目录里的 .infra-agent/；向下查状态目录里的 Root 登记处
（见 jobs.py 的「状态目录」），不枚举 git。在登记处的锁内，候选路径和已建立、建立中的每条登记都做双向的
祖先检查（只查目录会漏掉「父已登记、标记还没建」的空窗），再写一条带主机、进程号和进程启动时刻的
「建立中」登记，放锁之后建 .infra-agent/，最后改成已建立；父仓和子仓同时第一次启动也只有一个成功。
过期只由登记的归属主机判定：「建立中」的看那台主机上的进程（进程号加启动时刻，防进程号复用）还在不在，
不在就按目录有没有建成来补全或删掉；已建立的看 .infra-agent/ 还在不在。别的主机不清——几台主机可以各有
一份同名的私有目录（如各自的 /home/aor/Infra）而共用状态目录，看见同名路径证明不了看见的是同一个
文件系统。归属主机长期离线时它的登记清不掉，只能手动删。
第一次使用登记处时，在它的锁内从旧的 Job 登记补录仍有 .infra-agent/ 的 Root：第 5 片（引入 current 与代
之前的旧布局，下同）没有单独的 Root 表，反向检查用的是 Job 登记里的 root 字段。几台主机共用一个 Root 却没有共用状态目录时，跨主机的反向
嵌套查不出来。
"""
from pathlib import Path

from . import jobs, store
from .context import Refused


def _device(path):
    # Root 被删掉时看仍存在的最近祖先；挂载消失、底下露出另一个文件系统时保留登记。
    for parent in (path, *path.parents):
        try:
            return parent.stat().st_dev
        except FileNotFoundError:
            continue


def _legacy(ctx):
    found = {}
    for path in (*ctx.state.glob("jobs/*.json"), *ctx.state.glob("host/*/jobs/*.json")):
        job = store.read(path)
        if not job or not job.get("root"):
            continue
        root = Path(job["root"])
        if (root / ".infra-agent").is_dir():
            key = (job["host"], str(root))
            found[key] = {"root": str(root), "host": job["host"], "pending": None,
                          "device": _device(root) if job["host"] == ctx.host else None}
    return list(found.values())


def _live(ctx, entries):
    kept = []
    for entry in entries:
        root = Path(entry["root"])
        if entry["host"] == ctx.host and entry["device"] in (None, _device(root)):
            pending = entry["pending"]
            if pending is None or not jobs.process_alive(pending):
                try:
                    (root / ".infra-agent").stat()
                except FileNotFoundError:
                    continue
                entry["pending"] = None
        kept.append(entry)
    return kept


def establish(ctx, root):
    root = Path(root)
    registry = ctx.state / "roots"
    registry.mkdir(parents=True, exist_ok=True)
    table = registry / "roots.json"
    with store.locked(registry):
        entries = store.read(table)
        if entries is None:
            entries = _legacy(ctx)
        entries = _live(ctx, entries)
        store.write(table, entries)  # 即使下面拒绝本次申请，也保留补录与过期清理。
        for parent in root.parents:
            if (parent / ".infra-agent").is_dir():
                raise Refused(f"{root} 处在另一个 Root 之内：{parent}")
        for entry in entries:
            other = Path(entry["root"])
            if root in other.parents or other in root.parents:
                raise Refused(f"{root} 和已登记的 Root {other} 嵌套（主机 {entry['host']}）。")
        mine = next((e for e in entries if e["root"] == str(root) and e["host"] == ctx.host), None)
        if mine is None or mine["pending"] is not None:
            entries.append({"root": str(root), "host": ctx.host, "pending": jobs.this_process(ctx),
                            "device": _device(root)})
        store.write(table, entries)

    (root / ".infra-agent").mkdir(exist_ok=True)
    with store.locked(registry):
        entries = [e for e in store.read(table) if (e["host"], e["root"]) != (ctx.host, str(root))]
        entries.append({"root": str(root), "host": ctx.host, "pending": None, "device": _device(root)})
        store.write(table, entries)
