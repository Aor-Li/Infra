from .support import Case, option


class Spawn(Case):
    def setUp(self):
        super().setUp()
        self.start_job()

    def test_spawn_opens_an_unfocused_tab_that_runs_the_resume_command(self):
        out = self.ok("spawn", "--role", "reviewer", "--label", "审阅改动", "审阅 open.txt 的改动", run="r1").stdout

        self.assertEqual(out.strip(), "r2")
        (call,) = self.rex_calls()
        head, command = call[: call.index("--")], call[call.index("--") + 1:]
        run_dir = self.root / ".infra-agent/jobs" / self.job / "runs" / "r2"
        self.assertEqual(head[:2], ["window", "new"])
        self.assertEqual(head[2], "审阅改动")
        self.assertIn("--focus=false", head)
        self.assertIn("--keep-open", head)
        self.assertEqual(head[head.index("-s") + 1], "block:main")
        self.assertEqual(option(head, "-c"), [str(run_dir)])  # 只读 Role 以 Run 目录为启动目录
        # 身份全在命令的参数里：Rex 重启后用同一条命令把它接回来
        self.assertEqual(option(head, "--env"), [])
        self.assertEqual(command, ["infra", "agent", "resume", f"{self.job}/r2"])

    def test_the_tab_starts_the_role_from_the_catalog_with_the_ticket(self):
        self.ok("spawn", "--role", "reviewer", "审阅 open.txt 的改动", run="r1")

        self.assertEqual(self.rex_calls()[0][2], "审阅 open.txt 的改动")
        launch = self.enter("r2")

        run_dir = self.dir_of("r2")
        argv = launch["argv"]
        self.assertEqual(argv[0], "--session-id")
        self.assertEqual(argv[2:5], ["--role", "reviewer", "--"])
        self.assertIn("审阅 open.txt 的改动", argv[5])
        self.assertIn(str(self.root), argv[5])
        self.assertIn(str(run_dir), argv[5])
        self.assertNotIn("--plugin-dir", argv)
        self.assertIn("infra agent report", argv[-1])
        self.assertIn("收到新指令或答复，做完后再次 report", argv[-1])
        self.assertEqual(launch["cwd"], str(run_dir))
        self.assertEqual(
            {k: launch["env"][k] for k in ("INFRA_AGENT_JOB", "INFRA_AGENT_RUN", "INFRA_AGENT_ROOT")},
            {"INFRA_AGENT_JOB": self.job, "INFRA_AGENT_RUN": "r2", "INFRA_AGENT_ROOT": str(self.root)},
        )

    def test_a_spawned_run_is_recorded_as_running_and_holds_a_read_occupancy(self):
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")

        shown = self.json("show", run="r1")
        (run,) = shown["runs"]
        self.assertEqual(
            (run["run"], run["role"], run["access"], run["status"], run["block"]),
            ("r2", "reviewer", "read", "running", "block:b1"),
        )
        self.assertEqual(run["workdir"], str(self.root))
        self.assertEqual(
            [(o["run"], o["access"]) for o in shown["occupancy"]], [("r2", "read")]
        )

    def test_several_readers_may_share_the_root(self):
        self.ok("spawn", "--role", "reviewer", "a", run="r1")
        self.assertEqual(self.ok("spawn", "--role", "reviewer", "b", run="r1").stdout.strip(), "r3")
        self.assertEqual(len(self.json("show", run="r1")["occupancy"]), 2)

    def test_spawn_is_refused_for_a_role_the_caller_may_not_delegate(self):
        err = self.refused("spawn", "--role", "orchestrator", "x", run="r1")
        self.assertIn("reviewer", err)
        self.assertIn("implementer", err)
        self.assertEqual(self.rex_calls(), [])

    def test_a_delegated_run_cannot_spawn(self):
        self.ok("spawn", "--role", "reviewer", "x", run="r1")
        err = self.refused("spawn", "--role", "reviewer", "y", run="r2")
        self.assertIn("委派", err)

    def test_spawn_outside_rex_is_refused(self):
        err = self.refused("spawn", "--role", "reviewer", "x", run="r1", rex=False)
        self.assertIn("Rex", err)
        self.assertEqual(self.json("show", run="r1")["runs"], [])

    def test_workdir_must_be_inside_the_root(self):
        err = self.refused("spawn", "--role", "reviewer", "--workdir", str(self.tmp), "x", run="r1")
        self.assertIn("Root", err)

    def test_a_run_whose_tab_could_not_be_opened_does_not_stay_running(self):
        err = self.refused("spawn", "--role", "reviewer", "审", run="r1", extra={"FAKE_REX_FAIL": "1"})

        self.assertIn("没能开出标签页", err)
        shown = self.json("show", run="r1")
        self.assertEqual([r["status"] for r in shown["runs"]], ["exited"])
        self.assertEqual(shown["occupancy"], [])
        self.ok("spawn", "--role", "implementer", "改", run="r1")  # 占用登记没有被它留住


class SpawnWithoutTask(Case):
    def test_first_spawn_creates_the_record_dir(self):
        job = self.start_job()
        self.ok("spawn", "--role", "reviewer", "x", run="r1")
        self.assertTrue((self.root / ".infra-agent/jobs" / job / "runs" / "r2").is_dir())
