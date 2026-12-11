import json
import subprocess

from .support import Case


class Wait(Case):
    def setUp(self):
        super().setUp()
        self.start_job()
        self.ok("begin", "feature", run="r1")
        self.ok("spawn", "--role", "reviewer", "a", run="r1")
        self.ok("spawn", "--role", "reviewer", "b", run="r1")

    def report(self, run, verdict):
        run_dir = self.root / ".infra-agent" / self.job / "state" / "runs" / run
        self.ok("report", verdict, run=run, stdin="x", cwd=run_dir)

    def test_wait_returns_when_any_listed_run_reports(self):
        waiting = self.start("wait", "r2", "r3", "--json", run="r1")
        with self.assertRaises(subprocess.TimeoutExpired):
            waiting.wait(timeout=0.5)  # 两个都还在 running，应当继续阻塞

        self.report("r3", "done")

        out, _ = waiting.communicate(timeout=5)
        self.assertEqual(waiting.returncode, 0)
        self.assertEqual(json.loads(out), {"changed": [{"run": "r3", "status": "done"}], "attention": [], "timeout": False})

    def test_stray_files_beside_the_run_directories_are_ignored(self):
        runs = self.root / ".infra-agent" / self.job / "state" / "runs"
        (runs / ".mcp.json").write_text("")
        (runs / "scratch").mkdir()

        shown = json.loads(self.ok("show", "--json", run="r1").stdout)

        self.assertEqual([r["run"] for r in shown["runs"]], ["r2", "r3"])

    def test_wait_reports_a_run_whose_process_vanished_as_exited(self):
        self.set_block("block:b1", "exited")

        out = self.json("wait", "r2", run="r1")

        self.assertEqual(out["changed"], [{"run": "r2", "status": "exited"}])
        shown = self.json("show", run="r1")
        self.assertEqual(shown["runs"][0]["status"], "exited")
        self.assertEqual([o["run"] for o in shown["occupancy"]], ["r3"])

    def test_wait_gives_up_after_the_timeout_without_changing_anything(self):
        out = self.json("wait", "r2", "--timeout", "0.2", run="r1")

        self.assertEqual(out, {"changed": [], "attention": [], "timeout": True})
        self.assertEqual(self.json("show", run="r1")["runs"][0]["status"], "running")

    def test_a_delegated_run_cannot_wait(self):
        self.assertIn("Delegated Run", self.refused("wait", "r3", run="r2"))

    def test_waiting_for_an_unknown_run_is_refused(self):
        self.assertIn("r9", self.refused("wait", "r9", run="r1"))


class ShowRun(Case):
    def test_show_notices_a_vanished_run_without_waiting(self):
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "a", run="r1")
        self.set_block("block:b1", "gone")

        self.assertEqual(self.json("show", "r2", run="r1")["status"], "exited")
