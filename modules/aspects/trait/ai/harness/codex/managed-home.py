"""为受管 Codex 准备账号专属配置目录，然后 exec 原生入口（含 resume）。"""

import fcntl
import os
from pathlib import Path
import sys
import json
import tomllib
from tempfile import NamedTemporaryFile


def update_rule(path, data):
    if path.is_file() and path.read_bytes() == data:
        return
    with NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        temp.write(data)
    os.replace(temp.name, path)


def main():
    rule, *command = sys.argv[1:]
    role = command[0] == "--role"
    program, *args = command[1:] if role else command
    base = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").resolve()
    # 嵌套委派会继承上级的环境，点名其它账号时 agentctl 会先换好 CODEX_HOME。
    if os.environ.get("INFRA_CODEX_MANAGED_HOME") == str(base):
        base = base.parent
    home = base / "infra-managed"
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (home / "setup.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        # 0.177.3 刷新 auth.json 会解析软链后原子替换；写锁也要指向同一账号。
        # 会话、写锁与数据库同属一份历史，旧 Run 在切换配置目录后仍能 resume。
        dirs = ("sessions", "archived_sessions", "thread-writer-locks", ".hook-trust")
        for name in dirs:
            (base / name).mkdir(mode=0o700, exist_ok=True)
        files = ("config.toml", "auth.json", "auth.lock", "auth.json.lock",
                 "history.jsonl", "session_index.jsonl", "AGENTS.md", "AGENTS.override.md",
                 "hooks.json", "hooks", "skills", "plugins", "managed_config.toml")
        for name in (*dirs, *files):
            target = base / name
            link = home / name
            if name in ("skills", "plugins", "hooks"):
                target.mkdir(mode=0o700, exist_ok=True)
            if not link.is_symlink():
                link.symlink_to(target)
            elif link.readlink() != target:
                raise RuntimeError(f"unexpected managed Codex link: {link}")

        # Codex 只加载普通 .rules 文件；日常规则用保留前缀镜像，受管会话自己批准的
        # default.rules 留在此目录。每次启动都同步删除已从日常配置撤销的规则。
        rules = home / "rules"
        rules.mkdir(mode=0o700, exist_ok=True)
        managed_rule = Path(rule).read_bytes()
        update_rule(rules / "infra-agent.rules", managed_rule)
        expected = set()
        for source in (base / "rules").glob("*.rules"):
            if source.is_symlink() or not source.is_file():
                continue
            name = "inherited-" + source.name
            data = source.read_bytes()
            if source.name == "infra-agent.rules" and data == managed_rule:
                continue
            expected.add(name)
            update_rule(rules / name, data)
        for stale in rules.glob("inherited-*.rules"):
            if stale.name not in expected:
                stale.unlink()

    os.environ.setdefault("CODEX_SQLITE_HOME", str(base))
    os.environ["CODEX_HOME"] = str(home)
    os.environ["INFRA_CODEX_MANAGED_HOME"] = str(home)
    if role:
        # _default 只管未显式配置的插件，逐个覆盖个人和项目已登记的插件及 MCP。
        plugins = set()
        servers = set()
        cwd = Path.cwd()
        for path in (base / "config.toml", *((d / ".codex/config.toml") for d in (*cwd.parents, cwd))):
            if path.is_file():
                with path.open("rb") as file:
                    config = tomllib.load(file)
                plugins.update(config.get("plugins", {}))
                servers.update(config.get("mcp_servers", {}))
        plugins.difference_update(("_default", "program-status@infra", "managed-run@infra", "rex@infra"))
        # 整表 TOML 可表达含点的名字；-c 的左侧键不解析引号。
        for field, names in (("plugins", plugins), ("mcp_servers", servers)):
            if names:
                items = ", ".join(f"{json.dumps(n, ensure_ascii=False)}={{enabled=false}}" for n in sorted(names))
                args = ["-c", f"{field}={{{items}}}", *args]
    os.execvp(program, [program, *args])


if __name__ == "__main__":
    main()
