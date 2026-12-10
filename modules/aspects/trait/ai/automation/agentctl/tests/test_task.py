from .support import Case


class Begin(Case):
    def test_begin_creates_the_record_dir_and_takes_the_task_lock(self):
        job = self.start_job()

        self.ok("begin", "feature", run="r1")

        self.assertTrue((self.root / ".infra-agent" / job).is_dir())
        exclude = (self.root / ".git/info/exclude").read_text().splitlines()
        self.assertIn("/.infra-agent/", exclude)
        shown = self.json("show", run="r1")
        self.assertEqual(shown["task"]["playbook"], "feature")
        self.assertEqual(shown["task"]["status"], "active")

    def test_begin_is_refused_while_another_job_has_a_task_in_this_root(self):
        first = self.start_job()
        self.ok("begin", "feature", run="r1")
        second = self.start_job()

        err = self.refused("begin", "fix", run="r1", job=second)

        self.assertIn(first, err)
        self.assertIn("feature", err)

    def test_begin_needs_a_run_that_may_delegate(self):
        self.start_job()
        self.assertIn("infra agent run", self.refused("begin", "feature"))  # 用户本人

        reviewer = self.start_job("--role", "reviewer")
        self.assertIn("委派", self.refused("begin", "feature", run="r1", job=reviewer))


class Nesting(Case):
    def test_a_root_inside_another_root_is_refused(self):
        self.start_job()
        self.ok("begin", "feature", run="r1")
        inner = self.root / "services" / "api"
        inner.mkdir(parents=True)
        job = self.start_job(cwd=inner)

        err = self.refused("begin", "feature", run="r1", job=job, root=inner, cwd=inner)

        self.assertIn(str(self.root), err)
        self.assertFalse((inner / ".infra-agent").exists())

    def test_a_root_containing_another_root_is_refused(self):
        inner = self.root / "services" / "api"
        inner.mkdir(parents=True)
        self.start_job(cwd=inner)
        self.ok("begin", "feature", run="r1", root=inner, cwd=inner)
        outer = self.start_job()

        err = self.refused("begin", "feature", run="r1", job=outer)

        self.assertIn(str(inner), err)
        self.assertFalse((self.root / ".infra-agent").exists())


class Finish(Case):
    def test_finish_releases_the_task_lock_for_the_next_task(self):
        self.start_job()
        self.ok("begin", "feature", run="r1")

        self.ok("finish", run="r1")

        self.assertEqual(self.json("show", run="r1")["task"]["status"], "finished")
        self.ok("begin", "fix", run="r1")
        self.assertEqual(self.json("show", run="r1")["task"]["playbook"], "fix")

    def test_finish_abandon_records_the_task_as_abandoned(self):
        self.start_job()
        self.ok("begin", "feature", run="r1")

        self.ok("finish", "--abandon", run="r1")

        self.assertEqual(self.json("show", run="r1")["task"]["status"], "abandoned")

    def test_finish_without_a_task_is_refused(self):
        self.start_job()
        self.assertIn("begin", self.refused("finish", run="r1"))
