"""保留账号、权限与用户级守卫 hook，只为本次 Role 关闭个人插件。"""

import json
import os
from pathlib import Path
import sys


def read_json(path):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return {}


def main():
    program, *args = sys.argv[1:]
    # --settings 来自本 Role 的启动表，其后才是以 -- 分隔的用户输入。
    index = args.index("--settings") + 1
    settings = json.loads(Path(args[index]).read_text())
    home = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    plugins = set(read_json(home / "plugins/installed_plugins.json").get("plugins", {}))
    plugins.update(read_json(home / "settings.json").get("enabledPlugins", {}))
    for folder in (home / "skills").glob("*"):
        manifest = folder / ".claude-plugin/plugin.json"
        if manifest.is_file() or (folder / "hooks/hooks.json").is_file():
            plugins.add(read_json(manifest).get("name", folder.name) + "@skills-dir")
    settings["enabledPlugins"] = {
        plugin: False for plugin in sorted(plugins)
        if not plugin.endswith("@builtin") and plugin not in ("program-status@skills-dir", "rex-hooks@skills-dir")
    }
    args[index] = json.dumps(settings)
    os.execvp(program, [program, *args])


if __name__ == "__main__":
    main()
