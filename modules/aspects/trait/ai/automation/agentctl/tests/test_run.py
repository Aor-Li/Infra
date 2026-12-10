from .support import Case


class Run(Case):
    def test_run_starts_orchestrator_in_place_and_leaves_root_untouched(self):
        self.ok("run")

        launch = self.launches()[0]
        self.assertEqual(launch["argv"][:2], ["--session-id", launch["argv"][1]])
        # 有委派权的 Main Run 叠加 Playbook 插件
        self.assertEqual(
            launch["argv"][2:], ["--plugin-dir", "/store/infra-plugin", "--role", "orchestrator"]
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

        self.assertEqual(self.root_files(), [])
        self.assertEqual(self.rex_calls(), [])

    def test_run_inside_another_root_warns_but_still_starts(self):
        self.start_job()
        self.ok("begin", "feature", run="r1")
        inner = self.root / "services"
        inner.mkdir()

        p = self.ok("run", cwd=inner)

        self.assertIn(str(self.root), p.stderr)
        self.assertEqual(self.launches()[-1]["cwd"], str(inner))

    def test_run_with_an_unknown_role_is_refused_and_names_the_known_ones(self):
        err = self.refused("run", "--role", "nobody")
        self.assertIn("orchestrator", err)
        self.assertEqual(self.json("list"), [])


class ShowText(Case):
    def test_show_prints_a_readable_summary_by_default(self):
        self.start_job()
        self.ok("begin", "feature", run="r1")
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")
        run_dir = self.root / ".infra-agent" / self.job / "state" / "runs" / "r2"
        self.ok("report", "done", run="r2", stdin="结论：有 1 处问题\n细节……\n", cwd=run_dir)

        out = self.ok("show", run="r1").stdout

        self.assertIn("feature", out)
        self.assertIn("r2", out)
        self.assertIn("reviewer", out)
        self.assertIn("done", out)
        self.assertIn(str(run_dir / "report-1.md"), out)
        self.assertNotIn("{", out)

    def test_runs_without_delegation_rights_do_not_get_the_playbook_plugin(self):
        self.start_job("--role", "reviewer")
        self.assertNotIn("--plugin-dir", self.launches()[0]["argv"])
        self.ok("run", "--bare")
        self.assertNotIn("--plugin-dir", self.launches()[1]["argv"])
