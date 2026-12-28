from .support import Case


class Run(Case):
    def test_run_starts_orchestrator_in_place_and_registers_the_root(self):
        self.ok("run")

        launch = self.launches()[0]
        self.assertEqual(launch["argv"][:2], ["--session-id", launch["argv"][1]])
        self.assertEqual(
            launch["argv"][2:], ["--role", "orchestrator"]
        )
        self.assertEqual(launch["cwd"], str(self.root))
        self.assertEqual(launch["env"]["INFRA_AGENT_RUN"], "r1")
        self.assertEqual(launch["env"]["INFRA_AGENT_ROOT"], str(self.root))

        jobs = self.json("list")
        self.assertEqual(len(jobs), 1)
        self.assertEqual(jobs[0]["job"], launch["env"]["INFRA_AGENT_JOB"])
        self.assertEqual(jobs[0]["root"], str(self.root))
        self.assertEqual(jobs[0]["role"], "orchestrator")
        self.assertEqual(jobs[0]["host"], "hostA")
        self.assertEqual(jobs[0]["status"], "active")

        self.assertTrue((self.root / ".infra-agent").is_dir())
        self.assertEqual(self.rex_calls(), [])

    def test_bare_inside_another_root_uses_the_callers_directory(self):
        self.start_job()
        inner = self.root / "services"
        inner.mkdir()

        p = self.ok("run", "--bare", cwd=inner)

        self.assertFalse(p.stderr)
        self.assertEqual(self.launches()[-1]["cwd"], str(inner))

    def test_two_workdirs_use_one_root_and_resume_in_the_original_directory(self):
        for sub in ("src", "tests"):
            workdir = self.root / sub
            workdir.mkdir()
            job = self.start_job(cwd=workdir, activate="bound")
            self.ok("resume", job, cwd=self.tmp, activate="bound")
            for launch in self.launches()[-2:]:
                self.assertEqual(launch["cwd"], str(workdir))
                self.assertEqual(launch["env"]["INFRA_AGENT_TEST_ENV"], str(workdir))
                self.assertEqual(launch["env"]["INFRA_AGENT_ROOT"], str(self.root))
            self.assertFalse((workdir / ".infra-agent").exists())
            self.ok("stop", job)

    def test_bare_repository_and_its_wrapper_are_refused_and_list_worktrees(self):
        layout = self.tmp / "project"
        layout.mkdir()
        self.git("init", "--bare", ".bare", repo=layout)
        (layout / ".git").write_text("gitdir: ./.bare\n")
        self.git("worktree", "add", "--orphan", "-b", "work", "work", repo=layout)
        for cwd in (layout, layout / ".bare"):
            self.assertIn(str(layout / "work"), self.refused("run", cwd=cwd))
            self.assertFalse((cwd / ".infra-agent").exists())
        self.start_job(cwd=layout / "work")

    def test_run_with_an_unknown_role_is_refused_and_names_the_known_ones(self):
        err = self.refused("run", "--role", "nobody")
        self.assertIn("orchestrator", err)
        self.assertEqual(self.json("list"), [])


class ShowText(Case):
    def test_show_prints_a_readable_summary_by_default(self):
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")
        run_dir = self.root / ".infra-agent/jobs" / self.job / "runs" / "r2"
        self.ok("report", "done", run="r2", stdin="结论：有 1 处问题\n细节……\n", cwd=run_dir)

        out = self.ok("show", run="r1").stdout

        self.assertIn(str(self.dir_of("r1")), out)
        self.assertIn("r2", out)
        self.assertIn("reviewer", out)
        self.assertIn("done", out)
        self.assertIn(str(next(run_dir.glob("report-1-*.md"))), out)
        self.assertNotIn("{", out)

    def test_bare_injects_no_prompt_or_role_and_creates_no_root_files(self):
        self.ok("run", "--bare", activate="broken", extra={"OSC7577_TOKEN": "native"})
        self.assertEqual(self.launches()[0]["argv"], [])
        self.assertEqual(self.launches()[0]["env"], {})
        self.assertTrue(self.launches()[0]["token"])
        self.assertEqual(list(self.state.iterdir()), [])
        self.assertEqual(self.rex_calls(), [])
        self.assertFalse((self.root / ".infra-agent").exists())

    def test_feature_can_start_directly_and_delegate_but_cannot_be_delegated_yet(self):
        job = self.start_job("--role", "feature")
        self.assertEqual(self.launches()[-1]["argv"][2:], ["--role", "feature"])
        self.assertTrue(self.dir_of("r1").is_dir())
        self.ok("spawn", "--role", "reviewer", "审", run="r1")
        self.assertIn("不能委派", self.refused("spawn", "--role", "feature", "实现", run="r1"))
        for command in ("begin", "finish"):
            self.refused(command, run="r1")
