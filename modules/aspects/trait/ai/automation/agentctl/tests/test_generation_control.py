import json

from .support import Case


class Control(Case):
    def setUp(self):
        super().setUp()
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "验收", run="r1")
        self.current = self.root / ".infra-agent/current"

    def snapshot(self):
        return {p: (p.stat().st_mtime_ns, p.read_bytes())
                for p in (self.root / ".infra-agent").rglob("*") if p.is_file()}

    def test_show_is_read_only_and_host_b_cannot_wait_or_probe_host_a(self):
        self.set_block("block:b1", "gone")
        before = self.snapshot()
        calls = self.rex_calls()
        remote = self.json("show", self.job, host="hostB")
        self.assertEqual(remote["runs"][0]["status"], "running")
        self.assertEqual(remote["runs"][0]["liveness"], "存活未核实")
        container = self.json("show", self.job, extra={"INFRA_AGENT_ELSEWHERE": "1"})
        self.assertEqual(container["runs"][0]["liveness"], "存活未核实")
        self.assertIn("hostA", self.refused("wait", "r2", run="r1", host="hostB"))
        self.assertEqual(self.rex_calls(), calls)
        self.assertEqual(self.json("show", self.job)["runs"][0]["status"], "exited")
        self.assertEqual(self.snapshot(), before)

    def test_show_publishes_nothing_and_concurrent_controls_journal_the_report_once(self):
        self.ok("report", "done", run="r2", stdin="审阅完成")
        before = self.snapshot()
        for _ in range(2):
            shown = self.json("show", "r2", run="r2")
            self.assertEqual(shown["status"], "done")
            self.assertEqual(len(shown["reports"]), 1)
        self.assertEqual(self.snapshot(), before)
        waiters = [self.start("wait", "r2", run="r1") for _ in range(2)]
        for p in waiters:
            stdout, stderr = p.communicate(timeout=15)
            self.assertEqual(p.returncode, 0, stdout + stderr)
        lines = (self.job_meta() / "journal.jsonl").read_text().splitlines()
        self.assertEqual(sum(json.loads(line)["event"] == "run-reported" for line in lines), 1)

    def test_incompatible_actions_refuse_and_hooks_are_silent(self):
        record = json.loads(self.current.read_text())
        record["protocol"] += 1
        self.current.write_text(json.dumps(record))
        before = self.snapshot()
        for args, who in [
            (["run"], {}), (["resume", self.job], {}), (["stop", self.job], {}),
            (["spawn", "--role", "reviewer", "审阅"], {"run": "r1"}),
            (["pause"], {"run": "r1"}), (["unpause"], {"run": "r1"}),
            (["wait", "r2"], {"run": "r1"}), (["send", "r2", "继续"], {"run": "r1"}),
            (["close", "r2", "--force"], {"run": "r1"})]:
            with self.subTest(args=args):
                self.assertIn("reset", self.refused(*args, **who))
        for action in (("attention", "permission"), ("session", "stale")):
            self.ok(*action, run="r2")
        self.assertIn(str(record["protocol"]), self.ok("show", self.job).stdout)
        self.assertEqual(self.snapshot(), before)
        self.ok("run", "--bare")

    def test_incompatible_root_is_viewable_with_no_local_job_index(self):
        current = json.loads(self.current.read_text())
        current["protocol"] += 1
        self.current.write_text(json.dumps(current))
        shown = self.json("show", state=self.tmp / "stateB", host="hostB")
        self.assertEqual(shown["current"], current)
        self.assertEqual(shown["materials"], str(self.root / ".infra-agent/jobs"))

    def test_restore_never_reconstructs_a_missing_local_registration_from_root(self):
        (self.state / "host/hostA/jobs" / f"{self.job}.json").unlink()
        before = self.launches()
        self.refused("resume", self.job)
        self.refused("resume", self.job + "/r2")
        self.assertEqual(self.launches(), before)

    def test_missing_current_cannot_prove_a_reset_or_discard_local_state(self):
        self.current.rename(self.current.with_name("unmounted-current"))
        self.assertIn("current", self.refused("stop", self.job))
        self.assertTrue((self.state / "host/hostA/jobs" / f"{self.job}.json").is_file())
