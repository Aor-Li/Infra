"""Home Manager 激活时搬迁旧的本机状态。旧 Job 的 host 决定由哪台主机接收。"""
import errno
import shutil
import tempfile
import subprocess
import sys
from pathlib import Path

from . import store
from .context import Context


def move_job(ctx, source, old_path):
    record = store.read(old_path)
    if not record or record.get("host") != ctx.host:
        return
    new_path = ctx.host_state / "jobs" / old_path.name
    if new_path.exists() and store.read(new_path) != record:
        print(f"保留旧 Job 登记 {old_path}：目标 {new_path} 已有不同内容。", file=sys.stderr)
        return
    # Nix 的间接 GC root 按绝对路径登记。确认新位置已固定，再移走旧链接。
    old_links = source / "gcroots" / old_path.stem
    new_links = ctx.host_state / "gcroots" / old_path.stem
    if old_links.is_dir():
        for link in old_links.iterdir():
            if not link.is_symlink():
                raise ValueError(f"旧 GC root 不是符号链接：{link}")
            target = link.resolve(strict=True)
            dest = new_links / link.name
            if dest.is_symlink() and dest.resolve() != target:
                raise ValueError(f"GC root 指向不同路径，保留 {link} 和 {dest}")
            if not dest.is_symlink():
                new_links.mkdir(parents=True, exist_ok=True)
                subprocess.run(["nix-store", "--add-root", str(dest), "--realise", str(target)],
                               check=True)
            link.unlink()
        old_links.rmdir()
    new_path.parent.mkdir(parents=True, exist_ok=True)
    store.write(new_path, record)
    old_path.unlink()


def move_accounts(ctx, source):
    old = source / "accounts"
    target = ctx.account_root
    if not old.is_dir() or old.resolve() == target.resolve():
        return
    target.mkdir(mode=0o700, parents=True, exist_ok=True)
    with store.locked(target):
        for account in old.iterdir():
            if not account.is_dir() or account.is_symlink():
                continue
            dest = target / account.name
            if dest.exists() or dest.is_symlink():
                print(f"已有账号目录 {dest}，保留原目录 {account}。", file=sys.stderr)
                continue
            try:
                account.rename(dest)
            except OSError as exc:
                if exc.errno != errno.EXDEV:
                    raise
                # 本机目录迁到共享盘。整份复制成功才发布，保留旧副本供核对。
                with tempfile.TemporaryDirectory(dir=target) as tmp:
                    staged = Path(tmp) / account.name
                    shutil.copytree(account, staged, symlinks=True)
                    staged.rename(dest)


def migrate(ctx):
    sources = dict.fromkeys((ctx.state.resolve(), Path(ctx.environ["HOME"]) / ".local/state/infra/agent"))
    ctx.state.mkdir(parents=True, exist_ok=True)
    with store.locked(ctx.state):
        for source in sources:
            for path in sorted((source / "jobs").glob("*.json")):
                move_job(ctx, source, path)
            move_accounts(ctx, source)


if __name__ == "__main__":
    migrate(Context())
