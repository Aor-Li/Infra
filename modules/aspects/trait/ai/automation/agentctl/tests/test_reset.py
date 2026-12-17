import json

from .support import Case


class Reset(Case):
    def test_reset_preview_and_continuation(self):
        old = self.start_job()
        base = self.root / ".infra-agent"
        current = json.loads((base / "current").read_text())
        preview = self.ctl("reset", stdin="no\n")
        self.assertNotEqual(preview.returncode, 0)
        for text in (str(self.root), current["generation"], current["host"], "协议", "进程", "所有 Job"):
            self.assertIn(text, preview.stdout)
        self.refused("reset", run="r1", stdin="yes\n")
        self.ok("reset", host="hostB", stdin="yes\n")
        self.assertTrue((base / "meta" / current["generation"]).is_dir())
        new = self.start_job("--continue-from", old)
        self.assertNotEqual(new, old)
        self.assertIn(str(base / "jobs" / old), self.launches()[-1]["argv"][-1])
        self.ok("reset", host="hostC", stdin="yes\n")
        self.ok("stop", old)
        shown = self.json("show", old)
        self.assertEqual(shown["status"], "obsolete")
        self.assertEqual(shown["current"]["host"], "hostC")
        self.assertEqual(shown["materials"], str(base / "jobs" / old))
        self.refused("resume", old)

    def test_confirmation_cannot_reset_a_replacement_generation(self):
        import subprocess
        self.start_job()
        with subprocess.Popen(self.command(("reset",), {}), cwd=self.root, env=self.env(),
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True) as proc:
            while True:
                line = proc.stdout.readline()
                self.assertTrue(line)
                if "yes" in line:
                    break
            self.ok("reset", stdin="yes\n")
            current = (self.root / ".infra-agent/current").read_bytes()
            _, err = proc.communicate("yes\n", timeout=5)
            self.assertIn("确认", err)
            self.assertNotEqual(proc.returncode, 0)
            self.assertEqual((self.root / ".infra-agent/current").read_bytes(), current)

    def test_process_exit_immediately_before_and_after_replacing_current(self):
        import os
        from .support import PKG_PARENT
        old = self.start_job()
        current = self.root / ".infra-agent/current"
        before = current.read_bytes()
        for after in (False, True):
            probes = self.tmp / f"probe-{after}"
            probes.mkdir()
            (probes / "sitecustomize.py").write_text(
                "import os\n"
                "original = os.replace\n"
                "def replace(src, dst):\n"
                f"    if str(dst) != {str(current)!r}: return original(src, dst)\n"
                f"    if {after!r}: original(src, dst)\n"
                "    os._exit(91)\n"
                "os.replace = replace\n")
            result = self.ctl("reset", stdin="yes\n",
                              extra={"PYTHONPATH": os.pathsep.join([str(probes), str(PKG_PARENT)])})
            self.assertEqual(result.returncode, 91)
            if after:
                self.assertNotEqual(current.read_bytes(), before)
                self.start_job("--continue-from", old)
            else:
                self.assertEqual(current.read_bytes(), before)
                self.ok("resume", old)
