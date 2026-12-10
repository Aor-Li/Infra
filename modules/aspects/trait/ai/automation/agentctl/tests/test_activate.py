from .support import HERE, Case

ACTIVATE = str(HERE / "fakes" / "fake-activate")


class Activate(Case):
    """Run 启动时激活 Workdir 上已有的 Project 绑定；程序只认识传入的激活程序的约定。"""

    def test_a_delegated_run_starts_inside_the_environment_bound_to_its_workdir(self):
        self.start_job()
        sub = self.root / "pkg"
        sub.mkdir()

        self.ok("spawn", "--role", "reviewer", "--workdir", str(sub), "审", run="r1", activate="bound")

        (call,) = self.rex_calls()
        command = call[call.index("--") + 1:]
        self.assertEqual(command[:4], [ACTIVATE, str(sub), "--", "fake-harness"])
        self.assertEqual(self.json("show", "r2", run="r1")["devenv"], "已激活")

    def test_an_unbound_workdir_starts_without_an_environment_and_says_so(self):
        self.start_job()

        self.ok("spawn", "--role", "reviewer", "审", run="r1", activate="unbound")

        (call,) = self.rex_calls()
        self.assertEqual(call[call.index("--") + 1], "fake-harness")
        self.assertIn("没有绑定", self.json("show", "r2", run="r1")["devenv"])

    def test_spawn_fails_when_the_binding_exists_but_cannot_be_activated(self):
        self.start_job()

        err = self.refused("spawn", "--role", "reviewer", "审", run="r1", activate="broken")

        self.assertIn("环境求值失败", err)
        self.assertEqual(self.rex_calls(), [])
        self.assertEqual(self.json("show", run="r1")["runs"], [])

    def test_without_an_activation_program_runs_start_plainly(self):
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "审", run="r1")
        self.assertIn("本机没有 Env", self.json("show", "r2", run="r1")["devenv"])

    def test_the_main_run_is_started_inside_the_environment_bound_to_the_root(self):
        self.start_job(activate="bound")

        (launch,) = self.launches()
        self.assertEqual(launch["env"]["INFRA_AGENT_TEST_ENV"], str(self.root))
        self.assertEqual(launch["cwd"], str(self.root))
        self.assertEqual(self.json("list")[0]["devenv"], "已激活")

    def test_the_main_run_keeps_the_environment_its_shell_already_activated(self):
        self.start_job(activate="broken", extra={"DEVENV_ROOT": str(self.root)})

        (launch,) = self.launches()
        self.assertNotIn("INFRA_AGENT_TEST_ENV", launch["env"])
        self.assertIn("沿用", self.json("list")[0]["devenv"])

    def test_run_registers_no_job_when_activation_fails(self):
        err = self.refused("run", activate="broken")

        self.assertIn("环境求值失败", err)
        self.assertEqual(self.json("list"), [])
        self.assertEqual(self.launches(), [])
