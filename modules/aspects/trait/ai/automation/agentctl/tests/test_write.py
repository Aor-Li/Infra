from .support import Case, option


class Write(Case):
    """委派写的 Run：干净检查、写的占用登记、回报时的 HEAD 对比。"""

    def setUp(self):
        super().setUp()
        self.base = self.commit("a.txt", "one\n")
        self.start_job()
        self.ok("begin", "feature", run="r1")

    def implementer(self, ticket="实现 a"):
        self.ok("spawn", "--role", "implementer", ticket, run="r1")

    def test_a_writing_run_starts_in_its_workdir_and_holds_a_write_occupancy(self):
        self.implementer()

        (call,) = self.rex_calls()
        self.assertEqual(option(call, "-c"), [str(self.root)])
        shown = self.json("show", run="r1")
        self.assertEqual(shown["runs"][0]["access"], "write")
        self.assertEqual([(o["run"], o["access"]) for o in shown["occupancy"]], [("r2", "write")])

    def test_a_writer_excludes_every_other_run_on_the_root(self):
        self.implementer()

        self.assertIn("r2", self.refused("spawn", "--role", "reviewer", "审", run="r1"))
        self.assertIn("r2", self.refused("spawn", "--role", "implementer", "再写", run="r1"))

    def test_a_writer_is_refused_while_readers_hold_the_root(self):
        self.ok("spawn", "--role", "reviewer", "审", run="r1")

        self.assertIn("r2", self.refused("spawn", "--role", "implementer", "写", run="r1"))

    def test_a_refused_delegation_leaves_no_trace(self):
        self.ok("spawn", "--role", "reviewer", "审", run="r1")
        self.refused("spawn", "--role", "implementer", "写", run="r1")
        self.ok("report", "done", run="r2", stdin="ok", cwd=self.dir_of("r2"))

        shown = self.json("show", run="r1")
        self.assertEqual([r["run"] for r in shown["runs"]], ["r2"])
        self.assertEqual(shown["runs"][0]["review"]["stale"], [])  # 没跑起来的写 Run 不让审阅过期
        self.assertEqual(shown["task"]["delegations"], 1)
        self.assertEqual(self.ok("spawn", "--role", "implementer", "写", run="r1").stdout.strip(), "r3")

    def test_delegating_a_write_is_refused_when_tracked_files_have_uncommitted_changes(self):
        (self.root / "a.txt").write_text("two\n")

        err = self.refused("spawn", "--role", "implementer", "写", run="r1")

        self.assertIn("a.txt", err)
        self.assertIn("提交", err)
        self.assertEqual(self.rex_calls(), [])
        self.assertEqual(self.json("show", run="r1")["runs"], [])

    def test_staged_content_also_blocks_a_write(self):
        (self.root / "b.txt").write_text("new\n")
        self.git("add", "b.txt")

        self.assertIn("b.txt", self.refused("spawn", "--role", "implementer", "写", run="r1"))

    def test_untracked_files_are_only_listed(self):
        (self.root / "scratch.txt").write_text("x\n")

        p = self.ok("spawn", "--role", "implementer", "写", run="r1")

        self.assertEqual(p.stdout.strip(), "r2")
        self.assertIn("scratch.txt", p.stderr)

    def test_report_records_which_repos_moved_since_the_round_began(self):
        self.implementer()
        head = self.commit("a.txt", "two\n")

        self.ok("report", "done", run="r2", stdin="改好了")

        (report,) = self.json("show", "r2", run="r1")["reports"]
        self.assertEqual(
            report["changes"],
            {"repos": [{"repo": str(self.root), "from": self.base, "to": head}], "uncommitted": []},
        )
        self.assertEqual(self.json("show", run="r1")["occupancy"], [])

    def test_report_shows_work_left_uncommitted(self):
        self.implementer()
        (self.root / "a.txt").write_text("half done\n")

        self.ok("report", "failed", run="r2", stdin="没做完")

        (report,) = self.json("show", "r2", run="r1")["reports"]
        self.assertEqual(report["changes"], {"repos": [], "uncommitted": [str(self.root)]})
        self.assertIn("未提交", self.ok("show", "r2", run="r1").stdout)


class Submodules(Case):
    """Root 下的仓是 Root 所在仓加登记过的 submodule。"""

    def setUp(self):
        super().setUp()
        self.lib_src = self.tmp / "lib-src"
        self.lib_src.mkdir()
        self.git("init", "-q", repo=self.lib_src)
        self.commit("lib.txt", "one\n", repo=self.lib_src)
        self.commit("a.txt", "one\n")
        self.git("submodule", "add", "-q", str(self.lib_src), "lib")
        self.git("commit", "-q", "-m", "add lib")
        self.lib = self.root / "lib"
        self.start_job()

    def test_uncommitted_changes_inside_a_submodule_block_a_write(self):
        (self.lib / "lib.txt").write_text("two\n")

        err = self.refused("spawn", "--role", "implementer", "写", run="r1")

        self.assertIn(str(self.lib), err)
        self.assertIn("lib.txt", err)

    def test_a_moved_submodule_pointer_does_not_count_as_uncommitted(self):
        self.commit("lib.txt", "two\n", repo=self.lib)  # 根仓里只剩指针变化

        self.ok("spawn", "--role", "implementer", "写", run="r1")

    def test_a_staged_submodule_pointer_does_not_count_either(self):
        self.commit("lib.txt", "two\n", repo=self.lib)
        self.git("add", "lib")

        self.ok("spawn", "--role", "implementer", "写", run="r1")

    def test_report_names_the_submodule_that_moved(self):
        self.ok("spawn", "--role", "implementer", "写", run="r1")
        head = self.commit("lib.txt", "two\n", repo=self.lib)

        self.ok("report", "done", run="r2", stdin="ok")

        (report,) = self.json("show", "r2", run="r1")["reports"]
        self.assertEqual([(c["repo"], c["to"]) for c in report["changes"]["repos"]],
                         [(str(self.lib), head)])
        self.assertEqual(report["changes"]["uncommitted"], [])
