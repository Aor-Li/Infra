import json
import time

from .support import Case


class JobSlot(Case):
    def test_slot_belongs_to_the_job_even_after_its_process_exits(self):
        first = self.start_job()
        error = self.refused("run", host="hostB")
        for part in (first, "orchestrator", "hostA", "pause", "stop"):
            self.assertIn(part, error)
        self.ok("pause", first, run="r1")
        second = self.start_job(host="hostB")
        self.assertIn(second, self.refused("unpause", first))
        self.ok("stop", second, host="hostB")
        self.ok("unpause", first)
        self.assertEqual(self.json("show", first)["status"], "active")

    def test_concurrent_run_and_unpause_cannot_both_take_the_slot(self):
        first = self.start_job()
        self.ok("pause", first)
        contenders = [self.start("unpause", first), self.start("run", host="hostB")]
        for p in contenders:
            p.communicate(timeout=15)
        self.assertEqual(sorted(p.returncode for p in contenders), [0, 1])

    def test_concurrent_runs_cannot_both_take_the_slot(self):
        contenders = [self.start("run"), self.start("run", host="hostB")]
        for p in contenders:
            p.communicate(timeout=15)
        self.assertEqual(sorted(p.returncode for p in contenders), [0, 1])

    def test_failed_exec_releases_the_slot(self):
        table = json.loads(self.catalog.read_text())
        argv = table["harnesses"]["fake"]["roles"]["orchestrator"]["argv"]
        original, argv[0] = argv[0], "/no-such-managed-harness"
        self.catalog.write_text(json.dumps(table))
        self.assertIn("没能启动", self.refused("run"))
        argv[0] = original
        self.catalog.write_text(json.dumps(table))
        self.start_job()

    def test_unpause_reports_head_changes_and_resume_preserves_pause(self):
        initial = self.commit("file", "before")
        first = self.start_job()
        self.ok("pause", first, run="r1")
        self.ok("session", "late-session", run="r1")
        self.assertIn("unpause", self.ok("resume", first).stdout)
        self.assertIn("late-session", self.launches()[-1]["argv"])
        self.assertEqual(self.json("show", first)["status"], "paused")
        moved = self.commit("file", "after")
        output = self.ok("unpause", first).stdout
        self.assertIn(initial[:9], output)
        self.assertIn(moved[:9], output)

    def test_pause_requires_a_clean_tree_and_refuses_active_children(self):
        self.commit("file", "before")
        first = self.start_job()
        (self.root / "file").write_text("dirty")
        self.assertIn("stash", self.refused("pause", first))
        self.git("restore", "file")
        self.ok("spawn", "--role", "reviewer", "review", run="r1")
        self.assertIn("r2", self.refused("pause", first))
        self.ok("report", "done", run="r2")
        self.ok("pause", first)
        self.assertIn("unpause", self.refused("spawn", "--role", "reviewer", "review", run="r1"))
        self.assertIn("unpause", self.refused("send", "r2", "again", run="r1"))
        self.enter("r2")
        self.assertEqual(self.json("show", "r2", run="r1")["status"], "done")

    def test_exited_child_cannot_reacquire_while_paused(self):
        first = self.start_job()
        self.ok("spawn", "--role", "implementer", "implement", run="r1")
        self.enter("r2")
        self.ok("pause", first)
        self.start_job(host="hostB")
        self.assertIn("unpause", self.refused("resume", f"{first}/r2"))
        shown = self.json("show", first)
        self.assertEqual(shown["runs"][0]["status"], "exited")
        self.assertEqual(shown["occupancy"], [])

    def test_user_pause_notifies_live_main_even_without_delegates(self):
        p = self.start("run", "--role", "implementer", extra={"FAKE_HARNESS_SLEEP": "15"})
        for _ in range(100):
            if self.launches():
                break
            time.sleep(0.05)
        job = self.launches()[0]["env"]["INFRA_AGENT_JOB"]
        self.ok("pause", job, cwd=self.tmp)
        self.assertIn("不要再改项目文件", self.sent()[-1][1])
        p.kill()

    def test_direct_reviewer_uses_its_material_dir_and_retains_overlap(self):
        self.commit("file", "before")
        sub = self.root / "src"
        sub.mkdir()
        writer = self.start_job()
        self.ok("pause", writer)
        reader = self.start_job("--role", "reviewer", cwd=sub)
        self.assertEqual(self.launches()[-1]["cwd"], str(self.dir_of("r1")))
        self.assertEqual(self.json("show", "r1", run="r1")["workdir"], str(sub))
        self.ok("unpause", writer)
        (self.root / "file").write_text("dirty")
        self.refused("pause", writer)
        self.git("restore", "file")
        self.ok("pause", writer)
        self.assertIn("期间同一个 Root 有执行中的写 Job", self.ok("show", reader).stdout)
        self.ok("stop", reader)
