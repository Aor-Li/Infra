"""磁盘上的状态：普通 JSON 文件，写入用临时文件加改名；journal 只追加。"""
import fcntl
import json
import os
import tempfile
from contextlib import contextmanager
from pathlib import Path


def read(path, default=None):
    try:
        return json.loads(Path(path).read_text())
    except FileNotFoundError:
        return default


def write(path, data):
    path = Path(path)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
        f.write("\n")
    os.replace(tmp, path)


def append(path, record):
    path = Path(path)
    with open(path, "a") as f:
        f.write(json.dumps(record, ensure_ascii=False) + "\n")


@contextmanager
def locked(directory, name=".lock", *, shared=False):
    """修改 directory 下共享文件的瞬间持有的锁。占用登记本身是文件内容，不是这把锁。"""
    directory = Path(directory)
    with open(directory / name, "r" if shared else "a") as f:
        fcntl.flock(f, fcntl.LOCK_SH if shared else fcntl.LOCK_EX)
        yield


def publish(path, data):
    """原子地发布完整文件，已有发布者时保留其结果。"""
    path = Path(path)
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(data, f, ensure_ascii=False)
        try:
            os.link(tmp, path)
        except FileExistsError:
            return False
        return True
    finally:
        os.unlink(tmp)
