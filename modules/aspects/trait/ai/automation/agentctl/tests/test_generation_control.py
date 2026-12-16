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
        self.assertIn("hostA", self.refused("wait", "r2", run="r1", host="hostB"))
        self.assertEqual(self.rex_calls(), calls)
        self.assertEqual(self.json("show", self.job)["runs"][0]["status"], "exited")
        self.assertEqual(self.snapshot(), before)

    def test_incompatible_actions_refuse_and_hooks_are_silent(self):
        record = json.loads(self.current.read_text())
        record["protocol"] += 1
        self.current.write_text(json.dumps(record))
        before = self.snapshot()
        for args, who in [
            (["run"], {}), (["resume", self.job], {}), (["stop", self.job], {}),
            (["spawn", "--role", "reviewer", "审阅"], {"run": "r1"}),
            (["begin", "feature"], {"run": "r1"}), (["finish"], {"run": "r1"}),
            (["wait", "r2"], {"run": "r1"}), (["send", "r2", "继续"], {"run": "r1"}),
            (["close", "r2", "--force"], {"run": "r1"})]:
            with self.subTest(args=args):
                self.assertIn("reset", self.refused(*args, **who))
        for action in (("attention", "permission"), ("session", "stale")):
            self.ok(*action, run="r2")
        self.assertIn(str(record["protocol"]), self.ok("show", self.job).stdout)
        self.assertEqual(self.snapshot(), before)
        self.ok("run", "--bare")
