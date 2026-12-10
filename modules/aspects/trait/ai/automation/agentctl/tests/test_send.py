from .support import Case


class Send(Case):
    def setUp(self):
        super().setUp()
        self.commit("a.txt", "one\n")
        self.start_job()
        self.ok("begin", "feature", run="r1")
        self.ok("spawn", "--role", "implementer", "实现 a", run="r1")

    def run_r2(self):
        return self.json("show", "r2", run="r1")

    def test_send_to_a_finished_run_starts_a_new_round(self):
        self.ok("report", "done", run="r2", stdin="第一轮")

        self.ok("send", "r2", "按审阅意见修 a.txt 第 1 行", run="r1")

        run = self.run_r2()
        self.assertEqual((run["status"], run["round"]), ("running", 2))
        ((block, text),) = self.sent()
        self.assertEqual(block, "block:b1")
        self.assertIn("按审阅意见修 a.txt 第 1 行", text)
        self.assertIn("report", text)
        self.assertEqual(
            [(o["run"], o["access"]) for o in self.json("show", run="r1")["occupancy"]],
            [("r2", "write")],
        )

    def test_each_round_is_reported_separately_against_its_own_starting_head(self):
        self.ok("report", "done", run="r2", stdin="第一轮")
        between = self.commit("a.txt", "main run 的修改\n")
        self.ok("send", "r2", "再改", run="r1")
        after = self.commit("a.txt", "第二轮\n")

        self.ok("report", "done", run="r2", stdin="第二轮")

        first, second = self.run_r2()["reports"]
        self.assertEqual((first["round"], second["round"]), (1, 2))
        self.assertNotEqual(first["evidence"], second["evidence"])
        self.assertEqual([(c["from"], c["to"]) for c in second["changes"]["repos"]],
                         [(between, after)])

    def test_a_new_round_repeats_the_clean_check(self):
        self.ok("report", "done", run="r2", stdin="x")
        (self.root / "a.txt").write_text("dirty\n")

        err = self.refused("send", "r2", "再改", run="r1")

        self.assertIn("a.txt", err)
        self.assertEqual((self.run_r2()["status"], self.run_r2()["round"]), ("done", 1))
        self.assertEqual(self.sent(), [])

    def test_a_new_round_needs_the_root_to_be_free_again(self):
        self.ok("report", "done", run="r2", stdin="x")
        self.ok("spawn", "--role", "reviewer", "审", run="r1")

        self.assertIn("r3", self.refused("send", "r2", "再改", run="r1"))
        self.assertEqual(self.run_r2()["status"], "done")

    def test_answering_a_blocked_run_keeps_it_in_the_same_round(self):
        self.ok("report", "blocked", run="r2", stdin="要不要改接口？")

        self.ok("send", "r2", "不改接口", run="r1")
        self.assertEqual((self.run_r2()["status"], self.run_r2()["round"]), ("running", 1))
        self.ok("report", "done", run="r2", stdin="做完了")

        first, second = self.run_r2()["reports"]
        self.assertEqual((first["verdict"], second["verdict"]), ("blocked", "done"))
        self.assertEqual((first["round"], second["round"]), (1, 1))
        with open(first["evidence"]) as f:
            self.assertEqual(f.read(), "要不要改接口？")

    def test_a_running_run_does_not_accept_send(self):
        err = self.refused("send", "r2", "快点", run="r1")
        self.assertIn("running", err)
        self.assertEqual(self.sent(), [])

    def test_a_run_whose_process_is_gone_cannot_be_continued(self):
        self.ok("report", "done", run="r2", stdin="x")
        self.set_block("block:b1", "exited")

        err = self.refused("send", "r2", "再改", run="r1")

        self.assertIn("spawn", err)
        self.assertEqual(self.run_r2()["status"], "done")

    def test_a_closed_run_does_not_accept_send(self):
        self.ok("report", "done", run="r2", stdin="x")
        self.ok("close", "r2", run="r1")
        self.assertIn("spawn", self.refused("send", "r2", "再改", run="r1"))

    def test_a_delegated_run_cannot_send(self):
        self.ok("report", "done", run="r2", stdin="x")
        self.assertIn("Delegated Run", self.refused("send", "r2", "x", run="r2"))

    def test_the_user_may_send_too(self):
        self.ok("report", "done", run="r2", stdin="x")
        self.ok("send", f"{self.job}/r2", "再改")
        self.assertEqual(self.run_r2()["round"], 2)
