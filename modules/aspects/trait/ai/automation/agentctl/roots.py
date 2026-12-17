"""跨协议的 Root 登记处。登记处的锁只用于读改登记表，建目录放在锁外。"""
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
