import json

from .race_support import PausedProcess


class Races(PausedProcess):
    def test_late_window_and_old_restore_and_hook_after_two_resets(self):
        old = self.start_job()
        old_env = self.launches()[-1]["env"]
        with self.paused(("spawn", "--role", "reviewer", "旧审阅"), """
            from agentctl import rex
            new_window = rex.new_window
            def delayed(*args, **kwargs):
                ids = new_window(*args, **kwargs)
                pause()
                return ids
            rex.new_window = delayed
        """, run="r1", extra=old_env) as proc:
            self.ok("reset", stdin="yes\n")
            self.ok("reset", stdin="yes\n")
            new = self.start_job()
            self.ok("spawn", "--role", "reviewer", "新审阅", run="r1")
            before = self.json("show", new)
            local = self.state / "host/hostA/jobs" / f"{new}.json"
            new_record = local.read_bytes()
            self.refused("resume", f"{old}/r2")
            self.ok("session", "stale", run="r1", job=old, extra=old_env)
        self.assertNotEqual(proc.returncode, 0)
        blocks = json.loads((self.rexdir / "blocks.json").read_text())
        self.assertEqual(blocks, {"block:b1": "gone", "block:b2": "alive"})
        self.assertEqual(self.json("show", new), before)
        self.assertEqual(local.read_bytes(), new_record)

    def test_stop_and_delayed_session_hook_cannot_restore_an_obsolete_registration(self):
        old = self.start_job()
        old_env = self.launches()[-1]["env"]
        with self.paused(("session", "late"), """
            from agentctl import jobs
            load = jobs.load
            def delayed(*args, **kwargs):
                job = load(*args, **kwargs)
                pause()
                return job
            jobs.load = delayed
        """, run="r1", job=old, extra=old_env):
            self.ok("reset", stdin="yes\n")
            self.ok("reset", stdin="yes\n")
            new = self.start_job()
            stopping = self.start("stop", old)
        _, err = stopping.communicate(timeout=5)
        self.assertEqual(stopping.returncode, 0, err)
        registrations = self.state / "host/hostA/jobs"
        self.assertFalse((registrations / f"{old}.json").exists())
        self.assertTrue((registrations / f"{new}.json").exists())

    def test_late_wait_and_leaf_report_and_hooks_leave_new_generation_untouched(self):
        old = self.start_job()
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")
        old_env = self.launches()[0]["env"]
        with self.paused(("wait", "r2"), """
            from agentctl import runs
            runs.time.sleep = lambda seconds: pause()
        """, run="r1") as wait:
            with self.paused(("report", "done"), """
                from pathlib import Path
                write = Path.write_text
                def delayed(path, *args, **kwargs):
                    result = write(path, *args, **kwargs)
                    if path.suffix == ".md":
                        pause()
                    return result
                Path.write_text = delayed
            """, run="r2", body="late") as report:
                self.ok("reset", stdin="yes\n")
                new = self.start_job()
                token = self.launches()[-1]["env"]["INFRA_AGENT_GENERATION"]
                dirs = [self.root / ".infra-agent/meta" / token,
                        self.root / ".infra-agent/jobs" / new, self.state / "host/hostA/jobs"]
                def snapshot():
                    return {p: p.read_bytes() for d in dirs for p in d.rglob("*") if p.is_file()}
                before = snapshot()
                self.ok("attention", "permission", run="r2", job=old, extra=old_env)
                self.ok("session", "late", run="r1", job=old, extra=old_env)
                self.refused("report", "failed", run="r2", job=old, host="hostA-cc", stdin="late")
        self.assertNotEqual(wait.returncode, 0)
        self.assertNotEqual(report.returncode, 0)
        self.assertEqual(before, snapshot())
