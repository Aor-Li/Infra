"""测试支架：临时 Root、临时状态目录、假的 harness 表和假的 rex。

测试只经三处观察行为：agentctl 的命令行（退出码、输出、show/list --json）、
假 rex 收到的调用、Root 下对外承诺的几处文件。
"""
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
PKG_PARENT = HERE.parent.parent

CATALOG = {
    "default_harness": "fake",
    "harnesses": {
        "fake": {
            "session": {"new": ["--session-id", "{session}"], "resume": ["--resume", "{session}"]},
            "bare": {"argv": ["fake-harness"]},
            "roles": {
                "orchestrator": {
                    "access": "write", "delegates": ["reviewer", "implementer"], "cwd": "workdir",
                    "argv": ["fake-harness", "--role", "orchestrator", "--", "{prompt}"],
                },
                "feature": {
                    "access": "write", "delegates": ["reviewer", "implementer"], "cwd": "workdir",
                    "argv": ["fake-harness", "--role", "feature", "--", "{prompt}"],
                },
                "reviewer": {
                    "access": "read", "delegates": [], "cwd": "run_dir",
                    "argv": ["fake-harness", "--role", "reviewer", "--", "{prompt}"],
                },
                "implementer": {
                    "access": "write", "delegates": [], "cwd": "workdir",
                    "argv": ["fake-harness", "--role", "implementer", "--", "{prompt}"],
                },
            },
        }
    },
}


def option(argv, name):
    return [argv[i + 1] for i, a in enumerate(argv) if a == name]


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

    def env(self, run=None, job=None, host="hostA", rex=True, root=None, state=None, extra=None,
            block="block:main"):
        env = {
            "PATH": f"{HERE / 'fakes'}:{os.environ['PATH']}",
            "PYTHONPATH": str(PKG_PARENT),
            "HOME": str(self.tmp),
            "GIT_CEILING_DIRECTORIES": str(self.tmp),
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
            env["REX_BLOCK"] = block
        if run:
            for launch in self.launches():
                identity = launch["env"]
                if identity.get("INFRA_AGENT_JOB") == (job or self.job) and "INFRA_AGENT_GENERATION" in identity:
                    env.setdefault("INFRA_AGENT_GENERATION", identity["INFRA_AGENT_GENERATION"])
                    break
            env["INFRA_AGENT_RUN"] = run
            env["INFRA_AGENT_JOB"] = job or self.job
            env["INFRA_AGENT_ROOT"] = str(root or self.root)
        return env

    def command(self, args, who, activate=None, via_infra=False):
        if activate:  # `infra` 在动作名之前传入的激活程序
            args = ("--env-activate", str(HERE / "fakes" / "fake-activate"), *args)
            who["extra"] = {**(who.get("extra") or {}), "FAKE_ACTIVATE": activate}
        if via_infra:  # 经假的 `infra` 分发器：它留在原地当父进程
            return [str(HERE / "fakes" / "infra"), "agent", *args]
        return [sys.executable, "-m", "agentctl", *args]

    def ctl(self, *args, cwd=None, stdin="", activate=None, via_infra=False, **who):
        return subprocess.run(
            self.command(args, who, activate, via_infra),
            cwd=cwd or self.root, env=self.env(**who), input=stdin,
            capture_output=True, text=True, timeout=30,
        )

    def start(self, *args, cwd=None, activate=None, via_infra=False, **who):
        """在后台启动一个动作，用于测试会阻塞的 wait 和还活着的 harness。"""
        p = subprocess.Popen(
            self.command(args, who, activate, via_infra), cwd=cwd or self.root,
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

    def sent(self):
        """经 rex send 送进各 pane 的输入：（block，正文）。"""
        p = self.rexdir / "calls.jsonl"
        calls = [json.loads(l) for l in p.read_text().splitlines()] if p.exists() else []
        return [(c["argv"][c["argv"].index("-b") + 1], c["stdin"])
                for c in calls if c["argv"][:1] == ["send"]]

    def git(self, *args, repo=None):
        p = subprocess.run(
            ["git", "-C", str(repo or self.root), "-c", "user.name=t", "-c", "user.email=t@t",
             "-c", "protocol.file.allow=always", *args],
            check=True, capture_output=True, text=True,
        )
        return p.stdout.strip()

    def commit(self, name, text, repo=None):
        """在仓里提交一个文件，返回新的 HEAD。"""
        repo = repo or self.root
        (repo / name).write_text(text)
        self.git("add", name, repo=repo)
        self.git("commit", "-q", "-m", name, repo=repo)
        return self.git("rev-parse", "HEAD", repo=repo)

    def enter(self, run, block="block:b1", **kw):
        """spawn 开出的标签页里发生的事：在那个 pane 里执行恢复命令。返回 harness 这次是怎样被启动的。
        假的 harness 记下启动方式就退出，所以之后这个 Run 的进程是「已经不在」。"""
        self.ok("resume", f"{self.job}/{run}", block=block, **kw)
        return self.launches()[-1]

    def enter_alive(self, run, block="block:b1", seconds="30", **kw):
        """同 enter，但 harness 一直活着。"""
        before = len(self.launches())
        kw["extra"] = {**(kw.get("extra") or {}), "FAKE_HARNESS_SLEEP": seconds}
        p = self.start("resume", f"{self.job}/{run}", block=block, **kw)
        for _ in range(200):
            if len(self.launches()) > before:
                return p
            time.sleep(0.05)
        self.fail("harness 没有启动：" + p.communicate(timeout=5)[1])

    def job_meta(self):
        token = json.loads((self.root / ".infra-agent/current").read_text())["generation"]
        return self.root / ".infra-agent/meta" / token / "jobs" / self.job

    def dir_of(self, run):
        return self.root / ".infra-agent/jobs" / self.job / "runs" / run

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
