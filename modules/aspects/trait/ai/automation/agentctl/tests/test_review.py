from .support import Case


class Review(Case):
    """只读的 Run 记下它开始时各仓的状态；show 据此标出未提交状态和过期。"""

    def setUp(self):
        super().setUp()
        self.base = self.commit("a.txt", "one\n")
        self.start_job()
        self.ok("begin", "feature", run="r1")

    def review(self):
        self.ok("spawn", "--role", "reviewer", "审 a.txt", run="r1")
        self.ok("report", "done", run="r2", stdin="没问题", cwd=self.dir_of("r2"))

    def verdict(self):
        return self.json("show", "r2", run="r1")["review"]

    def test_a_review_of_a_clean_committed_tree_is_current(self):
        self.review()
        self.assertEqual(self.verdict(), {"uncommitted": False, "stale": []})
        self.assertNotIn("过期", self.ok("show", "r2", run="r1").stdout)

    def test_a_review_started_on_uncommitted_changes_is_not_refused_but_marked(self):
        (self.root / "a.txt").write_text("wip\n")

        self.review()

        self.assertTrue(self.verdict()["uncommitted"])
        self.assertIn("未提交状态", self.ok("show", "r2", run="r1").stdout)
        prompt = self.rex_calls()[0][-1]
        self.assertIn("未提交", prompt)

    def test_a_review_goes_stale_once_a_writing_run_has_run_on_the_root(self):
        self.review()
        self.ok("spawn", "--role", "implementer", "修", run="r1")
        self.ok("report", "done", run="r3", stdin="没改动")

        (reason,) = self.verdict()["stale"]
        self.assertIn(f"{self.job}/r3", reason)
        self.assertIn("过期", self.ok("show", run="r1").stdout)

    def test_a_writer_from_another_job_on_the_same_root_also_makes_it_stale(self):
        self.review()
        first = self.job
        self.ok("finish", run="r1")
        second = self.start_job()
        self.ok("spawn", "--role", "implementer", "修", run="r1")

        self.job = first
        (reason,) = self.json("show", f"{first}/r2")["review"]["stale"]
        self.assertIn(f"{second}/r2", reason)

    def test_a_review_goes_stale_when_head_moves_without_any_delegated_writer(self):
        self.review()
        head = self.commit("a.txt", "main run 自己改的\n")

        (reason,) = self.verdict()["stale"]
        self.assertIn(self.base[:9], reason)
        self.assertIn(head[:9], reason)

    def test_a_writer_that_ran_before_the_review_does_not_make_it_stale(self):
        self.ok("spawn", "--role", "implementer", "写", run="r1")
        self.commit("a.txt", "two\n")
        self.ok("report", "done", run="r2", stdin="x")
        self.ok("spawn", "--role", "reviewer", "审", run="r1")
        self.ok("report", "done", run="r3", stdin="ok", cwd=self.dir_of("r3"))

        self.assertEqual(self.json("show", "r3", run="r1")["review"]["stale"], [])
