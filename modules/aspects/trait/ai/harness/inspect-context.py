"""在待检查的工作目录运行 python3 <本文件> codex 或 claude。仅输出清单，不提交模型回合。"""

import argparse
import json
import os
import re
import shutil
import socket
import subprocess
from pathlib import Path


def run(*args, stdin=None):
    return subprocess.run(
        args, input=stdin, text=True, stdout=subprocess.PIPE, check=True, timeout=45
    ).stdout


def tool_names(tools):
    return {
        tool["name"]: tool_names(tool["tools"]) if "tools" in tool else tool["type"]
        for tool in tools
        if "name" in tool
    }


def hook_sources(files):
    # 只列事件或插件模块名。配置中可直接内嵌命令和环境变量。
    sources = {}
    for path in files:
        if path.is_file():
            data = json.loads(path.read_text())
            if "hooks" in data or "modules" in data:
                sources[str(path)] = {
                    "events": sorted(data.get("hooks", {})), "modules": data.get("modules", [])
                }
    return sources


def codex():
    items = json.loads(run("codex", "debug", "prompt-input"))
    blocks = [c["text"] for item in items for c in item.get("content", []) if "text" in c]
    skills = []
    namespaces = []
    for block in blocks:
        roots = dict(re.findall(r"^- `(r\d+)` = `([^`]+)`$", block, re.M))
        for name, path in re.findall(r"^- (.+?): \(file: (.+?)\)$", block, re.M):
            root, _, rest = path.partition("/")
            skills.append({"name": name, "file": str(Path(roots[root]) / rest) if root in roots else path})
        if "Deferred tool namespaces:" in block:
            section = block.split("Deferred tool namespaces:", 1)[1].strip().splitlines()
            for line in section:
                if not line.startswith("- "):
                    break
                namespaces.append(line[2:].split(":", 1)[0])
    home = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
    return {
        "user_hook_files": hook_sources([home / "hooks.json"]),
        "cached_plugin_hook_files": hook_sources(sorted((home / "plugins/cache").glob("*/*/*/hooks/hooks.json"))),
        "rule_files": [str(p.resolve()) for p in sorted((home / "rules").glob("*.rules"))],
        "skills": skills,
        "tools": [tool_names(item["tools"]) for item in items if "tools" in item],
        "deferred_namespaces": namespaces,
        "instruction_headers": [line for block in blocks for line in block.splitlines()
                                if line.startswith("# AGENTS.md instructions for ")],
        "configured_mcp": [server["name"] for server in json.loads(run("codex", "mcp", "list", "--json"))],
    }


def claude():
    request = {"type": "control_request", "request_id": "inventory", "request": {"subtype": "initialize"}}
    output = run(
        "claude", "-p", "--no-session-persistence", "--verbose", "--input-format",
        "stream-json", "--output-format", "stream-json", stdin=json.dumps(request) + "\n",
    )
    events = [json.loads(line) for line in output.splitlines() if line.strip()]
    for event in events:
        reply = event.get("response", {})
        if event.get("type") == "control_response" and reply.get("request_id") == "inventory":
            data = reply["response"]
            home = Path(os.environ.get("CLAUDE_CONFIG_DIR", Path.home() / ".claude"))
            project = Path.cwd() / ".claude"
            return {
                "settings_hook_files": hook_sources([
                    home / "settings.json", project / "settings.json", project / "settings.local.json"
                ]),
                "cached_plugin_hook_files": hook_sources(sorted((home / "plugins/cache").glob("*/*/*/hooks/hooks.json"))),
                "skills_directory_hook_files": hook_sources(sorted((home / "skills").glob("*/hooks/hooks.json"))),
                "commands": [c["name"] for c in data["commands"]],
                "agents": [a["name"] for a in data["agents"]],
                "output_style": data["output_style"],
                "plugins": run("claude", "plugin", "list").strip().splitlines(),
            }
    raise RuntimeError("Claude 没有返回 initialize 响应")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("harness", choices=["claude", "codex"])
    name = parser.parse_args().harness
    result = {
        "host": socket.gethostname(),
        "cwd": str(Path.cwd()),
        "executable": str(Path(shutil.which(name) or name).resolve()),
        "version": run(name, "--version").strip(),
        **{"claude": claude, "codex": codex}[name](),
    }
    print(json.dumps(result, ensure_ascii=False, indent=2))
