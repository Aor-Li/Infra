import copy
import json

from .support import CATALOG, HERE, Case


class Accounts(Case):
    """具名账号：密钥文件注入、自带登录状态的账号目录、带启动器的账号。"""

    def setUp(self):
        super().setUp()
        self.commit("a.txt", "one\n")
        self.secret = self.tmp / "token"
        self.secret.write_text("s3cret-value\n")
        self.base = self.tmp / "base"
        (self.base / "skills").mkdir(parents=True)
        (self.base / "config.toml").write_text("x = 1\n")
        (self.base / "auth.json").write_text("the default login\n")
        catalog = copy.deepcopy(CATALOG)
        catalog["harnesses"]["other"] = copy.deepcopy(catalog["harnesses"]["fake"])
        for role in catalog["harnesses"]["other"]["roles"].values():
            role["argv"].insert(1, "--other")
        catalog["accounts"] = {
            "tok": {"harness": "fake", "about": "密钥账号", "secrets": {"ACCT_TOKEN": str(self.secret)}},
            "own": {"harness": "other", "about": "自带登录状态",
                    "env": {"ACCT_HOME": "{home}"},
                    "home": {"base": str(self.base), "share": ["config.toml", "skills", "absent"],
                             "proof": "auth.json"},
                    "login": ["fake-login"]},
            "box": {"harness": "fake", "about": "容器里的账号，只能用于 Delegated Run",
                    "launcher": [str(HERE / "fakes" / "fake-launcher"), "{cwd}"],
                    "main": False, "access": ["write"]},
        }
        self.catalog.write_text(json.dumps(catalog))

    def start_main(self, *args):
        self.start_job(*args)

    def everything_recorded(self):
        files = [p for d in (self.root / ".infra-agent", self.state) for p in d.rglob("*") if p.is_file()]
        return "".join(p.read_text(errors="replace") for p in files)

    # ── 密钥文件 ──

    def test_bare_selects_account_without_a_managed_environment(self):
        self.ok("run", "--bare", "--account", "tok", "--", "--resume", "native-id")
        self.assertEqual(self.launches()[0]["env"], {"ACCT_TOKEN": "s3cret-value"})
        self.assertEqual(self.launches()[0]["argv"], ["--resume", "native-id"])
        self.assertEqual(self.json("list"), [])
        self.assertIn("不能用来启动", self.refused("run", "--bare", "--account", "box"))

    def test_a_main_run_gets_the_secret_in_its_environment_and_nowhere_else(self):
        self.start_main("--account", "tok")

        self.assertEqual(self.launches()[-1]["env"]["ACCT_TOKEN"], "s3cret-value")
        shown = self.ok("show", run="r1").stdout
        self.assertIn("账号 tok", shown)
        self.assertNotIn("s3cret-value", shown + self.everything_recorded())

    def test_resuming_the_main_run_injects_the_secret_again(self):
        self.start_job("--account", "tok")
        self.secret.write_text("rotated\n")

        self.ok("resume", self.job)

        self.assertEqual(self.launches()[-1]["env"]["ACCT_TOKEN"], "rotated")

    def test_a_missing_secret_refuses_the_run_before_a_job_exists(self):
        self.secret.unlink()

        err = self.refused("run", "--account", "tok")

        self.assertIn("凭据", err)
        self.assertEqual(self.json("list"), [])

    def test_a_delegated_run_does_not_inherit_the_main_runs_account(self):
        self.start_main("--account", "tok")
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")

        self.assertNotIn("ACCT_TOKEN", self.enter("r2")["env"])

    def test_an_unknown_account_is_refused_with_the_known_ones(self):
        err = self.refused("run", "--account", "nope")
        self.assertIn("tok", err)

    def test_an_account_cannot_be_combined_with_another_harness(self):
        err = self.refused("run", "--account", "tok", "--harness", "other")
        self.assertIn("fake", err)

    # ── 自带登录状态 ──

    def test_an_account_that_was_never_logged_in_is_refused_with_the_login_command(self):
        self.start_main()

        err = self.refused("spawn", "--role", "reviewer", "--account", "own", "审阅", run="r1")

        self.assertIn("infra agent login own", err)

    def test_login_runs_in_the_account_directory_and_makes_the_account_usable(self):
        self.ok("login", "own")
        self.start_main()
        self.ok("spawn", "--role", "reviewer", "--account", "own", "审阅", run="r1")

        launched = self.enter("r2")

        home = self.state / "host" / "hostA" / "accounts" / "own"
        self.assertEqual(launched["env"]["ACCT_HOME"], str(home))
        self.assertIn("--other", launched["argv"])  # 账号决定 harness
        self.assertEqual((home / "auth.json").read_text(), "logged-in \n")  # 不是默认登录的那一份
        self.assertEqual((home / "config.toml").resolve(), self.base / "config.toml")
        self.assertEqual((home / "skills").resolve(), self.base / "skills")
        self.assertFalse((home / "absent").is_symlink())
        self.assertIn("other 账号 own", self.ok("show", "r2", run="r1").stdout)

    def test_two_hosts_sharing_state_have_separate_logins_and_process_records(self):
        self.ok("login", "own", "--", "A")
        self.assertIn("infra agent login own", self.refused("run", "--account", "own", host="hostB"))
        self.ok("login", "own", "--", "B", host="hostB")
        for host in ("hostA", "hostB"):
            local = self.state / "host" / host
            job = self.start_job("--role", "reviewer", "--account", "own", host=host)
            self.assertTrue((local / "jobs" / f"{job}.json").is_file())
            self.assertEqual((local / "accounts/own/auth.json").read_text(), f"logged-in {host[-1]}\n")

    def test_nodes_with_shared_accounts_use_one_login_and_separate_databases(self):
        shared = self.tmp / "shared" / "accounts"
        args = {"extra": {"INFRA_AGENT_SHARED_ACCOUNTS": str(shared)}}
        config = json.loads(self.catalog.read_text())
        config["accounts"]["own"]["env"]["ACCT_DATABASE"] = "{local_state}"
        self.catalog.write_text(json.dumps(config))
        self.ok("login", "own", host="hostA", **args)
        database_dirs = set()
        for host in ("hostA", "hostB"):
            self.start_job("--role", "reviewer", "--account", "own", host=host, state=self.tmp / host, **args)
            env = self.launches()[-1]["env"]
            self.assertEqual(env["ACCT_HOME"], str(shared / "own"))
            self.assertFalse(env["ACCT_DATABASE"].startswith(str(shared)))
            database_dirs.add(env["ACCT_DATABASE"])
        self.assertEqual(len(database_dirs), 2)
        self.assertEqual((shared / "own/auth.json").read_text(), "logged-in \n")

    def test_a_resumed_run_keeps_its_account_and_harness(self):
        self.ok("login", "own")
        self.start_main()
        self.ok("spawn", "--role", "reviewer", "--account", "own", "审阅", run="r1")
        self.enter("r2")

        again = self.enter("r2")

        self.assertEqual(again["argv"][0], "--resume")
        self.assertIn("--other", again["argv"])
        self.assertEqual(again["env"]["ACCT_HOME"], str(self.state / "host" / "hostA" / "accounts" / "own"))

    def test_login_passes_extra_arguments_to_the_login_command(self):
        self.ok("login", "own", "--", "--device-auth")

        self.assertEqual((self.state / "host" / "hostA" / "accounts" / "own" / "auth.json").read_text(), "logged-in --device-auth\n")

    def test_a_managed_run_cannot_log_in(self):
        self.start_job()
        self.assertIn("用户", self.refused("login", "own", run="r1"))

    def test_spawn_can_pick_another_harness_without_an_account(self):
        self.start_main()
        self.ok("spawn", "--role", "reviewer", "--harness", "other", "审阅", run="r1")

        launched = self.enter("r2")

        self.assertIn("--other", launched["argv"])
        self.assertNotIn("ACCT_HOME", launched["env"])

    # ── 启动器 ──

    def test_a_launcher_account_replaces_the_executable_and_gets_the_start_directory(self):
        self.start_main()
        self.ok("spawn", "--role", "implementer", "--account", "box", "实现", run="r1")

        launched = self.enter("r2")

        self.assertTrue(launched["launcher"])
        self.assertEqual(launched["argv"][:2], [str(self.root), "--session-id"])
        self.assertEqual(launched["env"]["INFRA_AGENT_RUN"], "r2")
        self.assertIn("未激活", self.json("show", "r2", run="r1")["devenv"])

    def test_role_prefix_runs_in_the_launcher_environment_on_start_and_resume(self):
        catalog = json.loads(self.catalog.read_text())
        catalog["harnesses"]["fake"]["roles"]["implementer"]["commandPrefix"] = ["adapter", "role settings"]
        catalog["accounts"]["box"]["launcher"] += ["{commandPrefix}", "--"]
        self.catalog.write_text(json.dumps(catalog))
        self.start_main()
        self.ok("spawn", "--role", "implementer", "--account", "box", "实现", run="r1")
        expected = [str(self.root), "adapter", "role settings", "--"]
        first = self.enter("r2")
        self.assertEqual(first["argv"][:5], [*expected, "--session-id"])
        second = self.enter("r2")
        self.assertEqual(second["argv"][:5], [*expected, "--resume"])

    def test_a_launcher_account_limited_to_write_roles_refuses_a_read_role(self):
        self.start_main()
        err = self.refused("spawn", "--role", "reviewer", "--account", "box", "审阅", run="r1")
        self.assertIn("write", err)

    def test_an_account_for_delegated_runs_cannot_start_a_main_run(self):
        err = self.refused("run", "--account", "box")
        self.assertIn("Main Run", err)

    # ── 列表 ──

    def test_accounts_lists_each_account_with_whether_it_is_usable(self):
        listed = {a["account"]: a for a in self.json("accounts")["accounts"]}

        self.assertTrue(listed["tok"]["usable"])
        self.assertFalse(listed["own"]["usable"])
        self.assertIn("login own", listed["own"]["state"])
        self.assertEqual(listed["own"]["harness"], "other")


class ReportedSession(Case):
    """harness 不能在启动时指定会话编号：编号由它的 hook 回报，接回时用回报的那个。"""

    def setUp(self):
        super().setUp()
        self.commit("a.txt", "one\n")
        catalog = copy.deepcopy(CATALOG)
        catalog["harnesses"]["fake"]["session"] = {"reported": True, "new": [], "resume": ["resume", "{session}"]}
        catalog["harnesses"]["fake"]["attention_grace"] = 30
        self.catalog.write_text(json.dumps(catalog))
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")

    def test_a_new_run_starts_without_a_session_argument(self):
        self.assertEqual(self.enter("r2")["argv"][0], "--role")

    def test_a_reported_session_is_used_to_resume_the_delegated_run(self):
        self.enter("r2")
        self.ok("session", "sess-42", run="r2", cwd=self.dir_of("r2"))

        again = self.enter("r2")

        self.assertEqual(again["argv"][:2], ["resume", "sess-42"])
        self.assertEqual(self.json("show", "r2", run="r1")["status"], "interrupted")

    def test_a_run_interrupted_before_any_session_was_reported_starts_over(self):
        first = self.enter("r2")

        again = self.enter("r2")

        self.assertEqual(again["argv"], first["argv"])  # 带着初始输入重新开始

    def test_a_reported_session_is_used_to_resume_the_main_run(self):
        self.ok("session", "main-7", run="r1")

        self.ok("resume", self.job)

        self.assertEqual(self.launches()[-1]["argv"][:2], ["resume", "main-7"])

    def test_a_main_run_without_a_reported_session_cannot_be_resumed(self):
        self.assertIn("会话编号", self.refused("resume", self.job))

    def test_wait_ignores_an_attention_mark_younger_than_the_harness_grace_period(self):
        self.enter_alive("r2")
        self.ok("attention", "permission", run="r2", cwd=self.dir_of("r2"))

        result = self.json("wait", "r2", "--timeout", "0.3", run="r1")

        self.assertTrue(result["timeout"])
        self.assertIn("需要用户处理", self.ok("show", "r2", run="r1").stdout)  # show 照常显示
