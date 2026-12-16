from .support import Case


class Report(Case):
    def setUp(self):
        super().setUp()
        self.start_job()
        self.ok("begin", "feature", run="r1")
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")
        self.run_dir = self.root / ".infra-agent/jobs" / self.job / "runs" / "r2"

    def run_r2(self):
        return self.json("show", run="r1")["runs"][0]

    def test_report_done_records_the_body_as_evidence_and_releases_occupancy(self):
        self.ok("report", "done", run="r2", stdin="发现 1 处问题：open.txt 第 2 行。\n", cwd=self.run_dir)

        run = self.run_r2()
        self.assertEqual(run["status"], "done")
        (report,) = run["reports"]
        self.assertEqual((report["verdict"], report["round"]), ("done", 1))
        with open(report["evidence"]) as f:
            self.assertEqual(f.read(), "发现 1 处问题：open.txt 第 2 行。\n")
        self.assertEqual(self.json("show", run="r1")["occupancy"], [])

    def test_report_only_writes_inside_its_own_run_dir(self):
        # 只读的 Run 在沙箱里只能写自己的 Run 目录，report 必须在这个限制下工作
        before = set(self.root_files())
        state_before = sorted(p.name for p in self.state.rglob("*"))

        self.ok("report", "done", run="r2", stdin="ok", cwd=self.run_dir)

        prefix = str(self.run_dir.relative_to(self.root)) + "/"
        new = set(self.root_files()) - before
        self.assertTrue(new)
        self.assertEqual([f for f in new if not f.startswith(prefix)], [])
        self.assertEqual(sorted(p.name for p in self.state.rglob("*")), state_before)

    def test_report_blocked_keeps_the_occupancy(self):
        self.ok("report", "blocked", run="r2", stdin="需要确认范围", cwd=self.run_dir)

        self.assertEqual(self.run_r2()["status"], "blocked")
        self.assertEqual(len(self.json("show", run="r1")["occupancy"]), 1)

    def test_report_is_refused_once_the_run_is_no_longer_running(self):
        self.ok("report", "failed", run="r2", stdin="x", cwd=self.run_dir)
        err = self.refused("report", "done", run="r2", stdin="y", cwd=self.run_dir)
        self.assertIn("failed", err)
        self.assertEqual(len(self.run_r2()["reports"]), 1)

    def test_report_is_only_for_delegated_runs(self):
        self.assertIn("Delegated Run", self.refused("report", "done", stdin="x"))
        self.assertIn("Delegated Run", self.refused("report", "done", run="r1", stdin="x"))

    def test_writer_publishes_the_heads_and_dirty_files_before_reconciliation(self):
        self.ok("close", "r2", "--force", run="r1")
        baseline = self.commit("tracked", "before")
        self.ok("spawn", "--role", "implementer", "修改", run="r1")
        (self.root / "tracked").write_text("during")
        self.ok("report", "done", stdin="完成", run="r3")
        self.commit("tracked", "after")
        report = self.json("show", "r3", run="r1")["reports"][0]
        self.assertEqual(report["snapshot"]["heads"][str(self.root)], baseline)
        self.assertEqual(report["snapshot"]["dirty"][str(self.root)], ["tracked"])
