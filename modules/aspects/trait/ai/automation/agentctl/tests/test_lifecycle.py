import time

from .support import Case


class WithReviewer(Case):
    def setUp(self):
        super().setUp()
        self.start_job()
        self.ok("begin", "feature", run="r1")
        self.ok("spawn", "--role", "reviewer", "a", run="r1")
        self.run_dir = self.root / ".infra-agent/jobs" / self.job / "runs" / "r2"

    def shown(self):
        return self.json("show", self.job)


class Close(WithReviewer):
    def test_close_shuts_the_pane_of_a_finished_run(self):
        self.ok("report", "done", run="r2", stdin="x", cwd=self.run_dir)

        self.ok("close", "r2", run="r1")

        self.assertIn(["window", "close", "window:w1"], self.rex_calls())
        self.assertEqual(self.shown()["runs"][0]["status"], "closed")

    def test_close_refuses_a_running_run_unless_forced(self):
        self.assertIn("--force", self.refused("close", "r2", run="r1"))
        self.assertEqual(self.shown()["runs"][0]["status"], "running")

        self.ok("close", "r2", "--force", run="r1")

        shown = self.shown()
        self.assertEqual(shown["runs"][0]["status"], "closed")
        self.assertEqual(shown["occupancy"], [])

    def test_a_delegated_run_cannot_close(self):
        self.assertIn("Delegated Run", self.refused("close", "r2", run="r2"))

    def test_finish_is_refused_while_a_delegated_run_holds_occupancy(self):
        self.assertIn("r2", self.refused("finish", run="r1"))
        self.ok("close", "r2", "--force", run="r1")
        self.ok("finish", run="r1")


class Stop(WithReviewer):
    def test_stop_refuses_while_delegated_runs_are_still_working(self):
        err = self.refused("stop", self.job)
        self.assertIn("r2", err)
        self.assertIn("--force", err)
        self.assertEqual(self.json("list")[0]["status"], "active")

    def test_forced_stop_ends_runs_and_releases_everything_but_keeps_records(self):
        self.ok("stop", self.job, "--force")

        shown = self.shown()
        self.assertEqual(shown["status"], "stopped")
        self.assertEqual(shown["runs"][0]["status"], "exited")
        self.assertEqual(shown["occupancy"], [])
        self.assertEqual(shown["task"]["status"], "abandoned")
        self.assertIn(["window", "close", "window:w1"], self.rex_calls())
        self.assertTrue((self.job_meta() / "runs/r2/run.json").exists())
        # Task 锁已释放：另一个 Job 可以在这个 Root 开始任务
        other = self.start_job()
        self.ok("begin", "fix", run="r1", job=other)

    def test_stop_closes_panes_of_finished_runs_without_force(self):
        self.ok("report", "done", run="r2", stdin="x", cwd=self.run_dir)
        self.ok("stop", self.job)
        self.assertEqual(self.shown()["runs"][0]["status"], "closed")

    def test_only_the_user_may_stop(self):
        self.assertIn("用户", self.refused("stop", self.job, run="r1"))

    def test_a_stopped_job_can_no_longer_delegate(self):
        self.ok("stop", self.job, "--force")
        self.assertIn("已停止", self.refused("spawn", "--role", "reviewer", "b", run="r1"))
        self.assertIn("已停止", self.refused("begin", "fix", run="r1"))


class Unlock(WithReviewer):
    def test_unlock_lists_what_it_will_clear_and_needs_confirmation(self):
        p = self.ctl("unlock", stdin="\n")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("feature", p.stdout)
        self.assertIn("r2", p.stdout)
        self.assertEqual(len(self.shown()["occupancy"]), 1)

    def test_confirmed_unlock_clears_occupancy_and_the_task_lock(self):
        self.ok("unlock", stdin="yes\n")

        self.assertEqual(self.shown()["occupancy"], [])
        other = self.start_job()
        self.ok("begin", "fix", run="r1", job=other)

    def test_unlock_is_refused_from_inside_any_managed_run(self):
        self.assertIn("用户", self.refused("unlock", run="r1", stdin="yes\n"))
        self.assertIn("用户", self.refused("unlock", run="r2", stdin="yes\n"))

    def test_unlock_works_from_another_host(self):
        self.ok("unlock", stdin="yes\n", host="hostB", state=self.tmp / "stateB")
        self.assertEqual(self.shown()["occupancy"], [])


class OtherHost(WithReviewer):
    def other(self, *args, **kw):
        return dict(host="hostB", state=self.tmp / "stateB", **kw)

    def test_another_host_can_list_and_show_the_job(self):
        jobs = self.json("list", **self.other())
        self.assertEqual([(j["job"], j["host"]) for j in jobs], [(self.job, "hostA")])
        shown = self.json("show", self.job, **self.other())
        self.assertEqual(shown["runs"][0]["status"], "running")

    def test_another_host_does_not_judge_runs_as_exited(self):
        self.set_block("block:b1", "gone")
        self.assertEqual(self.json("show", self.job, **self.other())["runs"][0]["status"], "running")

    def test_another_host_cannot_control_the_job(self):
        for action in (["stop", self.job], ["close", f"{self.job}/r2"], ["resume", self.job]):
            err = self.refused(*action, **self.other())
            self.assertIn("hostA", err, action)

    def test_another_host_respects_the_task_lock(self):
        self.ok("run", **self.other())
        theirs = self.launches()[-1]["env"]["INFRA_AGENT_JOB"]
        err = self.refused("begin", "fix", run="r1", job=theirs, **self.other())
        self.assertIn("hostA", err)


class Resume(Case):
    def test_resume_reopens_the_main_run_with_its_session_and_role(self):
        job = self.start_job()
        first = self.launches()[0]
        self.ok("begin", "feature", run="r1")

        self.ok("resume")

        again = self.launches()[1]
        self.assertEqual(
            again["argv"],
            ["--resume", first["argv"][1], "--plugin-dir", "/store/infra-plugin", "--role", "orchestrator"],
        )
        self.assertEqual(again["env"]["INFRA_AGENT_JOB"], job)
        self.assertEqual(again["env"]["INFRA_AGENT_RUN"], "r1")
        self.assertEqual(again["cwd"], str(self.root))

    def test_resume_is_refused_while_the_main_run_is_alive(self):
        running = self.start("run", extra={"FAKE_HARNESS_SLEEP": "5"})
        for _ in range(100):
            if self.launches():
                break
            time.sleep(0.05)
        job = self.launches()[0]["env"]["INFRA_AGENT_JOB"]

        err = self.refused("resume", job)

        self.assertIn("还在运行", err)
        running.kill()

    def test_resume_of_a_stopped_job_is_refused(self):
        job = self.start_job()
        self.ok("stop", job)
        self.assertIn("已停止", self.refused("resume", job))

    def test_a_bare_run_has_no_role_and_cannot_delegate(self):
        job = self.start_job("--bare")
        self.assertEqual(self.launches()[0]["argv"][2:], [])
        self.assertIn("委派", self.refused("begin", "feature", run="r1", job=job))
