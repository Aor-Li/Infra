import json

from .race_support import PausedProcess


class DelegationTree(PausedProcess):
    def setUp(self):
        super().setUp()
        catalog = json.loads(self.catalog.read_text())
        fake = catalog["harnesses"]["fake"]
        fake["nested_delegation"] = True
        fake["roles"]["orchestrator"]["delegates"].append("feature")
        catalog["harnesses"]["leaf-only"] = {**fake, "nested_delegation": False}
        catalog["accounts"] = {"box": {"harness": "fake", "nested_delegation": False}}
        self.catalog.write_text(json.dumps(catalog))
        self.base = self.commit("file", "initial")
        self.start_job()

    def feature(self):
        self.ok("spawn", "--role", "feature", "feature", run="r1")

    def tree(self):
        self.feature()
        self.ok("spawn", "--role", "implementer", "implement", run="r2")

    def test_parent_control_and_subtree_report(self):
        self.tree()
        for caller in ("r1", "r2"):
            self.assertEqual([r["parent"] for r in self.json("show", run=caller)["runs"]], ["r1", "r2"])
        self.assertIn("r3", self.refused("spawn", "--role", "implementer", "again", run="r2"))
        self.assertIn("直接", self.refused("send", "r3", "again", run="r1"))
        for verdict in ("done", "failed"):
            self.assertIn("r3", self.refused("report", verdict, run="r2"))
        head = self.commit("file", "implemented")
        self.ok("report", "done", run="r3")
        self.ok("report", "done", run="r2")
        report = self.json("show", "r2", run="r1")["reports"][0]
        self.assertEqual(report["changes"]["repos"][0]["to"], head)
        self.assertIn("父 Run", self.refused("send", f"{self.job}/r3", "again"))
        self.assertIn("父 Run", self.refused("spawn", "--role", "reviewer", "again", run="r2"))

    def test_only_main_wait_consumes_deep_attention_once(self):
        self.tree()
        self.ok("attention", "permission", run="r3")
        self.assertTrue(self.json("wait", "r3", "--timeout", "0", run="r2")["timeout"])
        waits = [self.start("wait", "r2", "--timeout", "0.3", "--json", run="r1") for _ in range(2)]
        alerts = [item for wait in waits for item in json.loads(wait.communicate(timeout=5)[0])["attention"]]
        self.assertEqual([a["block"] for a in alerts], ["block:b2"])
        self.ok("attention", "permission", run="r3")
        self.assertTrue(self.json("wait", "r2", "--timeout", "0", run="r1")["timeout"])
        self.ok("attention", "clear", run="r3")
        self.ok("attention", "permission", run="r3")
        self.assertEqual(self.json("wait", "r2", run="r1")["attention"][0]["run"], "r3")

    def test_limits_and_environment(self):
        for option, name in (("--account", "box"), ("--harness", "leaf-only")):
            self.assertIn("再委派", self.refused("spawn", "--role", "feature", option, name, "x", run="r1"))
        self.feature()
        catalog = json.loads(self.catalog.read_text())
        catalog["limits"] = {"delegations": 1}
        self.catalog.write_text(json.dumps(catalog))
        args = ("spawn", "--role", "reviewer", "review")
        self.assertIn("--over-limit", self.refused(*args, run="r2"))
        self.ok("report", "blocked", run="r2")
        self.ok("send", "r2", "同意", run="r1")
        self.ok(*args, "--over-limit", run="r2")
        catalog["limits"]["depth"] = 1
        self.catalog.write_text(json.dumps(catalog))
        self.assertIn("深度", self.refused(*args, "--over-limit", run="r2"))

    def test_orphan_excludes_siblings_and_force_retries_leaf_first(self):
        self.tree()
        self.set_block("block:b1", "gone")
        self.assertIn("r3", self.refused("spawn", "--role", "reviewer", "review", run="r1"))
        self.assertIn("r3", self.refused("close", "r2", run="r1"))
        self.refused("close", "r2", "--force", run="r1", extra={"FAKE_CLOSE_FAIL": "window:w2"})
        self.assertEqual([o["run"] for o in self.json("show", run="r1")["occupancy"]], ["r3"])
        self.ok("close", "r2", "--force", run="r1")
        self.assertEqual(self.json("show", run="r1")["occupancy"], [])
        self.assertEqual(self.rex_calls()[-2:], [["window", "close", "window:w2"], ["window", "close", "window:w1"]])

    def test_close_seals_pending_spawn(self):
        self.feature()
        with self.paused(("spawn", "--role", "reviewer", "x"), """
            from agentctl import rex
            original = rex.new_window
            def delayed(*args, **kw):
                pause()
                return original(*args, **kw)
            rex.new_window = delayed
        """, run="r2") as proc:
            self.assertIn("创建", self.refused("close", "r2", "--force", run="r1"))
            self.assertIn("关闭", self.refused("spawn", "--role", "reviewer", "late", run="r2"))
        self.assertNotEqual(proc.returncode, 0)
        self.ok("close", "r2", "--force", run="r1")
        self.assertEqual([r["status"] for r in self.json("show", run="r1")["runs"]], ["closed", "closed"])


    def test_all_three_sessions_resume_then_parent_wakes_child(self):
        self.tree()
        feature = self.enter_alive("r2", block="block:b1")
        leaf = self.enter_alive("r3", block="block:b2")
        for proc in (feature, leaf):
            proc.kill()
            proc.communicate()
        self.ok("resume", self.job)
        self.enter_alive("r2", block="block:b1")
        self.enter_alive("r3", block="block:b2")
        self.assertEqual([r["status"] for r in self.json("show", run="r1")["runs"]],
                         ["interrupted", "interrupted"])
        self.assertIn("父 Run", self.refused("send", "r3", "继续", run="r2"))
        self.ok("send", "r2", "继续", run="r1")
        self.ok("send", "r3", "继续", run="r2")

    def test_feature_reports_from_subdirectory_with_read_only_control_files(self):
        subdir = self.root / "src"
        subdir.mkdir()
        self.ok("spawn", "--role", "feature", "--workdir", str(subdir), "work", run="r1")
        self.ok("spawn", "--role", "implementer", "implement", run="r2")
        meta = self.job_meta().parent.parent
        lock = meta / "lock"
        lock.chmod(0o444)
        try:
            self.ok("report", "blocked", run="r2", cwd=subdir)
        finally:
            lock.chmod(0o644)
        self.ok("send", "r2", "继续", run="r1")
        self.ok("report", "done", run="r3")
        leaf_claim = meta / "occupancy" / f"{self.job}-r3.json"
        self.assertTrue(leaf_claim.exists())
        self.ok("report", "done", run="r2", cwd=subdir)
        self.assertTrue(leaf_claim.exists())
        reports = self.json("show", "r2", run="r1")["reports"]
        self.assertEqual([(r["verdict"], r["round"]) for r in reports], [("blocked", 1), ("done", 1)])

    def test_leaf_report_does_not_take_generation_lock(self):
        import fcntl
        self.tree()
        with (self.job_meta().parent.parent / "lock").open("a") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            self.ok("report", "done", run="r3")

    def test_force_close_between_window_creation_and_registration(self):
        self.feature()
        with self.paused(("spawn", "--role", "implementer", "work"), """
            from agentctl import rex
            create = rex.new_window
            def delayed(*args, **kwargs):
                result = create(*args, **kwargs)
                pause()
                return result
            rex.new_window = delayed
        """, run="r2") as opening:
            self.assertIn("创建", self.refused("close", "r2", "--force", run="r1"))
        self.assertNotEqual(opening.returncode, 0)
        self.ok("close", "r2", "--force", run="r1")
        self.assertEqual(set(json.loads((self.rexdir / "blocks.json").read_text()).values()), {"gone"})
        self.assertEqual(self.json("show", run="r1")["occupancy"], [])

    def test_late_leaf_publication_cannot_revive_closed_branch(self):
        self.tree()
        with self.paused(("report", "done"), """
            from agentctl import store
            publish = store.publish
            def delayed(path, data):
                pause()
                return publish(path, data)
            store.publish = delayed
        """, run="r3", body="finished") as reporting:
            self.ok("close", "r2", "--force", run="r1")
        self.assertEqual(reporting.returncode, 0)
        self.assertTrue(list(self.dir_of("r3").glob("report-*.json")))
        self.ok("wait", "r2", run="r1")
        view = self.json("show", run="r1")
        self.assertEqual([r["status"] for r in view["runs"]], ["closed", "closed"])
        self.assertEqual(view["runs"][-1]["reports"], [])
        self.assertEqual(view["occupancy"], [])

    def test_exited_leaf_restored_before_parent_needs_manual_resume(self):
        self.tree()
        self.enter("r2", block="block:b1")
        self.enter("r3", block="block:b2")
        self.ok("wait", "r2", run="r1")
        self.assertIn("父 Run", self.refused("resume", f"{self.job}/r3", block="block:b2"))
        self.enter_alive("r2", block="block:b1")
        self.ok("send", "r2", "继续", run="r1")
        self.enter_alive("r3", block="block:b2")
        self.assertEqual(self.json("show", "r3", run="r1")["status"], "interrupted")
