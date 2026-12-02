"""运行：带 PyYAML 的 Python -m unittest discover -s 本目录；需要 node。"""

import json
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ScriptTest(unittest.TestCase):
    def test_rendered_summary_and_emergency_profiles(self):
        template = (ROOT / "clash-script.js").read_text()
        values = {
            "__TEST_URL__": "https://example.com/204",
            "__AI_TEST__": "https://example.com/models",
            "__AI_EXPECT__": "401",
            "__ROUTE__": "订阅更新",
        }
        for key, value in values.items():
            template = template.replace(key, json.dumps(value, ensure_ascii=False))
        subs = [
            dict(name="Forest", key="forest", url="https://example.com/a", ai=False, summary=False),
            dict(name="JMS", key="jms", url="https://example.com/b", ai=True, summary=True),
        ]
        module = runpy.run_path(str(ROOT / "clash-converge.py"))
        render = module["render_script"]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "template.js"
            path.write_text(template)
            render.__globals__.update(
                TEMPLATE=str(path),
                verge_remotes=lambda: [dict(url=subs[1]["url"], name="summary.yaml")],
            )
            script = render(subs)
        # 直接执行最终脚本：语法必须有效，汇总订阅生成分流，救急订阅保持原样。
        check = r'''
const managed = main({}, "summary.yaml");
if (!managed["proxy-providers"].forest || !managed["proxy-providers"].jms)
  throw Error("missing providers");
if (!managed["proxy-groups"].some(g => g.name === "自动容灾"))
  throw Error("missing fallback group");
const emergency = {};
if (main(emergency, "other.yaml") !== emergency) throw Error("changed emergency profile");
'''
        result = subprocess.run(["node"], input=script + check, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
