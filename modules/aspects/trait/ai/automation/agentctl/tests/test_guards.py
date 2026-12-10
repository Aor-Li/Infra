import json

from .support import CATALOG, Case


class Guards(Case):
    """三个计数护栏：触发时拒绝，带 --over-limit 重试才放行并记入 journal。"""

    def setUp(self):
        super().setUp()
        self.catalog.write_text(json.dumps(
            {**CATALOG, "limits": {"live_runs": 2, "rounds": 2, "delegations": 4}}))
        self.commit("a.txt", "one\n")
        self.start_job()
        self.ok("begin", "feature", run="r1")

    def journal(self):
        p = self.root / ".infra-agent" / self.job / "state" / "journal.jsonl"
        return [json.loads(l) for l in p.read_text().splitlines()]

    def reviewer(self, *flags):
        return self.ctl("spawn", "--role", "reviewer", *flags, "审", run="r1")

    def test_too_many_live_runs_are_refused_until_the_user_agrees(self):
        self.reviewer(), self.reviewer()

        p = self.reviewer()
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("--over-limit", p.stderr)
        self.assertIn("用户", p.stderr)
        self.assertEqual(len(self.json("show", run="r1")["runs"]), 2)

        self.assertEqual(self.reviewer("--over-limit").stdout.strip(), "r4")
        over = [e for e in self.journal() if e["event"] == "over-limit"]
        self.assertEqual([(e["run"], e["action"]) for e in over], [("r4", "spawn")])

    def test_a_finished_run_still_counts_as_live_until_it_is_closed(self):
        self.reviewer(), self.reviewer()
        self.ok("report", "done", run="r2", stdin="x", cwd=self.dir_of("r2"))
        self.assertNotEqual(self.reviewer().returncode, 0)

        self.ok("close", "r2", run="r1")

        self.assertEqual(self.reviewer().returncode, 0)

    def test_rounds_of_one_run_are_capped(self):
        self.ok("spawn", "--role", "implementer", "写", run="r1")
        self.ok("report", "done", run="r2", stdin="1")
        self.ok("send", "r2", "第二轮", run="r1")
        self.ok("report", "done", run="r2", stdin="2")

        err = self.refused("send", "r2", "第三轮", run="r1")
        self.assertIn("--over-limit", err)
        self.assertEqual(self.json("show", "r2", run="r1")["round"], 2)

        self.ok("send", "r2", "--over-limit", "第三轮", run="r1")
        self.assertEqual(self.json("show", "r2", run="r1")["round"], 3)
        self.assertIn(("r2", "send"), [(e.get("run"), e.get("action")) for e in self.journal()
                                       if e["event"] == "over-limit"])

    def test_delegations_are_counted_across_the_task_including_new_rounds(self):
        for _ in range(3):  # 每次委派后关掉，存活数不触发
            run = self.reviewer().stdout.strip()
            self.ok("close", run, "--force", run="r1")
        self.ok("spawn", "--role", "implementer", "写", run="r1")  # 第 4 次
        self.ok("report", "done", run="r5", stdin="x")

        self.assertIn("委派", self.refused("send", "r5", "再来", run="r1"))
        self.ok("close", "r5", run="r1")
        self.assertIn("4", self.reviewer().stderr)

    def test_a_new_task_starts_counting_from_zero(self):
        for _ in range(4):
            run = self.reviewer().stdout.strip()
            self.ok("close", run, "--force", run="r1")
        self.assertNotEqual(self.reviewer().returncode, 0)

        self.ok("finish", run="r1")
        self.ok("begin", "feature", run="r1")

        self.assertEqual(self.reviewer().returncode, 0)
