from .race_support import PausedProcess


class Publication(PausedProcess):
    body_probe = """
            from pathlib import Path
            write_text = Path.write_text
            def delayed(path, *args, **kwargs):
                result = write_text(path, *args, **kwargs)
                if path.suffix == ".md":
                    pause()
                return result
            Path.write_text = delayed
        """

    def test_only_one_publication_even_if_publishers_overlap(self):
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")
        with self.paused(("report", "done"), self.body_probe, run="r2", body="first") as proc:
            other = self.start("report", "failed", run="r2")
        first_won = proc.returncode == 0
        other.communicate(timeout=5)
        self.assertNotEqual(first_won, other.returncode == 0)
        self.set_block("block:b1", "exited")
        verdict = "done" if first_won else "failed"
        self.assertIn(verdict, self.ok("wait", "r2", run="r1").stdout)
        reports = self.json("show", "r2", run="r1")["reports"]
        self.assertEqual([r["verdict"] for r in reports], [verdict])

    def test_late_report_does_not_reopen_a_forcibly_closed_run(self):
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")
        with self.paused(("report", "done"), self.body_probe, run="r2", body="late"):
            self.ok("close", "--force", "r2", run="r1")
        run = self.json("show", "r2", run="r1")
        self.assertEqual(run["status"], "closed")
        self.assertEqual(run["reports"], [])
