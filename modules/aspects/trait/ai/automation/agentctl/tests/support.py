"""测试支架：临时 Root、临时状态目录、假的 harness 表和假的 rex。

测试只经三处观察行为：agentctl 的命令行（退出码、输出、show/list --json）、
假 rex 收到的调用、Root 下对外承诺的几处文件。
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
PKG_PARENT = HERE.parent.parent

CATALOG = {
    "default_harness": "fake",
    "harnesses": {
        "fake": {
            "session": {"new": ["--session-id", "{session}"], "resume": ["--resume", "{session}"]},
            "plugin": ["--plugin-dir", "/store/infra-plugin"],
            "bare": {"argv": ["fake-harness"]},
            "roles": {
                "orchestrator": {
                    "access": "write", "delegates": ["reviewer"], "cwd": "workdir",
                    "argv": ["fake-harness", "--role", "orchestrator", "--", "{prompt}"],
                },
                "reviewer": {
                    "access": "read", "delegates": [], "cwd": "run_dir",
                    "argv": ["fake-harness", "--role", "reviewer", "--", "{prompt}"],
                },
            },
        }
    },
}


class Case(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.root = self.tmp / "root"
        self.state = self.tmp / "state"
        self.rexdir = self.tmp / "rex"
        for d in (self.root, self.state, self.rexdir):
            d.mkdir()
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        self.catalog = self.tmp / "catalog.json"
        self.catalog.write_text(json.dumps(CATALOG))
        self.harness_log = self.tmp / "harness.jsonl"

    def env(self, run=None, job=None, host="hostA", rex=True, root=None, state=None, extra=None):
        env = {
            "PATH": f"{HERE / 'fakes'}:{os.environ['PATH']}",
            "PYTHONPATH": str(PKG_PARENT),
            "HOME": str(self.tmp),
            "INFRA_AGENT_STATE": str(state or self.state),
            "INFRA_AGENT_CATALOG": str(self.catalog),
            "INFRA_AGENT_HOST": host,
            "INFRA_AGENT_POLL": "0.05",
            "PYTHONDONTWRITEBYTECODE": "1",
            "FAKE_HARNESS_LOG": str(self.harness_log),
            "FAKE_REX_DIR": str(self.rexdir),
        }
        env.update(extra or {})
        if rex:
            env["REX_BLOCK"] = "block:main"
        if run:
            env["INFRA_AGENT_RUN"] = run
            env["INFRA_AGENT_JOB"] = job or self.job
            env["INFRA_AGENT_ROOT"] = str(root or self.root)
        return env

    def ctl(self, *args, cwd=None, stdin="", **who):
        return subprocess.run(
            [sys.executable, "-m", "agentctl", *args],
            cwd=cwd or self.root, env=self.env(**who), input=stdin,
            capture_output=True, text=True, timeout=30,
        )

    def start(self, *args, cwd=None, **who):
        """在后台启动一个动作，用于测试会阻塞的 wait。"""
        p = subprocess.Popen(
            [sys.executable, "-m", "agentctl", *args], cwd=cwd or self.root,
            env=self.env(**who), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        def reap():
            p.kill()
            p.communicate()
        self.addCleanup(reap)
        return p

    def ok(self, *args, **kw):
        p = self.ctl(*args, **kw)
        self.assertEqual(p.returncode, 0, p.stderr + p.stdout)
        return p

    def refused(self, *args, **kw):
        p = self.ctl(*args, **kw)
        self.assertNotEqual(p.returncode, 0, p.stdout)
        return p.stderr

    def json(self, *args, **kw):
        return json.loads(self.ok(*args, "--json", **kw).stdout)

    def launches(self):
        if not self.harness_log.exists():
            return []
        return [json.loads(l) for l in self.harness_log.read_text().splitlines()]

    def rex_calls(self):
        p = self.rexdir / "calls.jsonl"
        return [json.loads(l)["argv"] for l in p.read_text().splitlines()] if p.exists() else []

    def set_block(self, block, state):
        p = self.rexdir / "blocks.json"
        blocks = json.loads(p.read_text())
        blocks[block] = state
        p.write_text(json.dumps(blocks))

    def root_files(self):
        return sorted(
            str(p.relative_to(self.root)) for p in self.root.rglob("*")
            if p.is_file() and ".git/" not in str(p.relative_to(self.root)) + "/"
        )

    # 常用前置：启动一个 Job 并返回它的编号
    def start_job(self, *args, cwd=None, **kw):
        self.ok("run", *args, cwd=cwd, **kw)
        self.job = self.launches()[-1]["env"]["INFRA_AGENT_JOB"]
        return self.job
