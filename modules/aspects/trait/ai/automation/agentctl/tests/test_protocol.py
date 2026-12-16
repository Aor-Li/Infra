import json
import re
import shutil

from agentctl.generation import PROTOCOL
from .support import Case, HERE, PKG_PARENT


class Protocol(Case):
    def sample(self):
        self.start_job()
        self.ok("begin", "feature", run="r1")
        self.ok("spawn", "--role", "implementer", "实现", run="r1")
        self.ok("report", "blocked", run="r2", stdin="等待答复")
        self.ok("wait", "r2", run="r1")
        self.ok("send", "r2", "继续", run="r1")
        self.ok("report", "done", run="r2", stdin="完成")
        self.ok("wait", "r2", run="r1")
        job = self.job_meta()
        run = json.loads((job / "runs/r2/run.json").read_text())
        self.assertEqual(run["status"], "done")
        self.assertEqual([(r["round"], r["verdict"]) for r in run["reports"]], [(1, "blocked"), (1, "done")])
        published = self.dir_of("r2") / f"report-{run['publication']}.json"
        def canonical(value):
            if isinstance(value, dict):
                return {canonical(k): canonical(v) for k, v in value.items()}
            if isinstance(value, list):
                return [canonical(v) for v in value]
            if isinstance(value, str):
                value = value.replace(str(self.root), "/sample/project").replace(self.job, "j000000000000000000000001")
                value = re.sub(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}", "<session>", value)
                return re.sub(r"[0-9a-f]{32}", "<token>", value)
            if isinstance(value, float):
                return 1700000000.0
            return value
        return {name: canonical(json.loads(path.read_text())) for name, path in {
            "manifest": job / "manifest.json", "run": job / "runs/r2/run.json", "report": published,
            "task": job.parent.parent / "task.json", "current": self.root / ".infra-agent/current",
        }.items()}

    def test_protocol_sample_and_blocked_send_done(self):
        expected = json.loads((HERE / "fixtures" / f"protocol-{PROTOCOL}.json").read_text())
        self.assertEqual(expected, self.sample())

    def test_other_builds_can_reuse_or_replace_a_generation(self):
        packages = {}
        for name in ("first", "compatible", "next"):
            parent = self.tmp / name
            dest = parent / "agentctl"
            shutil.copytree(PKG_PARENT / "agentctl", dest, ignore=shutil.ignore_patterns("tests", "__pycache__"))
            packages[name] = {"PYTHONPATH": str(parent)}
            if name == "next":
                version = dest / "generation.py"
                version.write_text(version.read_text().replace(f"PROTOCOL = {PROTOCOL}\n", f"PROTOCOL = {PROTOCOL + 1}\n"))
        old = self.start_job(extra=packages["first"])
        current = self.root / ".infra-agent/current"
        before = current.read_bytes()
        catalog = json.loads(self.catalog.read_text())
        catalog["harnesses"]["fake"]["roles"]["orchestrator"]["argv"].insert(1, "--new-instructions")
        self.catalog.write_text(json.dumps(catalog))
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1", extra=packages["compatible"])
        self.ok("show", old, extra=packages["compatible"])
        self.ok("resume", old, extra=packages["compatible"])
        self.assertIn("--new-instructions", self.launches()[-1]["argv"])
        self.assertEqual(current.read_bytes(), before)
        self.assertIn("reset", self.refused("resume", old, extra=packages["next"]))
        self.ok("show", old, extra=packages["first"])
        for name in ("first", "compatible"):
            shutil.rmtree(self.tmp / name)
        self.ok("reset", host="hostB", state=self.tmp / "stateB", extra=packages["next"], stdin="yes\n")
        self.assertEqual(json.loads(current.read_text())["protocol"], PROTOCOL + 1)
        new = self.start_job("--continue-from", old, host="hostB", state=self.tmp / "stateB", extra=packages["next"])
        self.assertNotEqual(new, old)
