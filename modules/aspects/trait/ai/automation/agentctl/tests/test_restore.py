from pathlib import Path
import base64
import hashlib
import json
import re

from .support import Case


class Interrupted(Case):
    """Delegated Run 的进程中断之后，用同一条恢复命令接回。"""

    def setUp(self):
        super().setUp()
        self.commit("a.txt", "one\n")
        self.start_job()
        self.ok("begin", "feature", run="r1")
        self.ok("spawn", "--role", "reviewer", "审阅", run="r1")

    def status(self, run="r2"):
        return self.json("show", run, run="r1")["status"]

    def held(self):
        return [(o["run"], o["access"]) for o in self.json("show", run="r1")["occupancy"]]

    def test_a_run_whose_process_is_gone_is_exited_even_though_its_pane_is_still_there(self):
        self.enter("r2")  # 假的 harness 启动后立刻退出；pane 在假 rex 里仍是 alive

        self.assertEqual(self.status(), "exited")
        self.assertEqual(self.held(), [])

    def test_a_run_is_running_while_its_process_lives(self):
        self.enter_alive("r2")
        self.assertEqual(self.status(), "running")

    def test_entering_again_resumes_the_session_and_marks_the_run_interrupted(self):
        first = self.enter("r2")

        again = self.enter("r2")

        self.assertEqual(again["argv"], ["--resume", first["argv"][1], "--role", "reviewer"])
        self.assertEqual(again["cwd"], str(self.dir_of("r2")))
        self.assertEqual(again["env"]["INFRA_AGENT_RUN"], "r2")
        shown = self.ok("show", "r2", run="r1").stdout
        self.assertIn("interrupted", shown)
        self.assertIn("send", shown)

    def impostor_path(self):
        """另一份同名的 harness，排在 PATH 最前面：恢复用的 shell 里 PATH 顺序可能和启动时不同。"""
        d = self.tmp / "other-bin"
        d.mkdir()
        exe = d / "fake-harness"
        exe.write_text("#!/bin/sh\necho impostor >> \"$FAKE_HARNESS_LOG.impostor\"\n")
        exe.chmod(0o755)
        return {"PATH": f"{d}:{self.env()['PATH']}"}

    def test_a_resumed_run_uses_the_executable_it_first_started_with(self):
        self.enter("r2")

        again = self.enter("r2", extra=self.impostor_path())

        self.assertEqual(again["argv"][0], "--resume")
        self.assertFalse(Path(str(self.harness_log) + ".impostor").exists())

    def test_a_resumed_main_run_uses_the_executable_it_first_started_with(self):
        self.ok("resume", self.job, extra=self.impostor_path())

        self.assertEqual(self.launches()[-1]["argv"][0], "--resume")
        self.assertFalse(Path(str(self.harness_log) + ".impostor").exists())

    def test_an_interrupted_run_keeps_its_occupancy(self):
        self.enter("r2")
        self.enter("r2")

        self.assertEqual(self.held(), [("r2", "read")])
        self.assertIn("r2", self.refused("spawn", "--role", "implementer", "写", run="r1"))

    def test_a_run_already_reconciled_as_exited_takes_its_occupancy_back(self):
        self.enter("r2")
        self.assertEqual(self.status(), "exited")  # Main Run 先被接回并对了账

        self.enter("r2")

        self.assertEqual(self.status(), "interrupted")
        self.assertEqual(self.held(), [("r2", "read")])

    def test_an_exited_run_is_not_resumed_onto_a_root_someone_else_now_writes(self):
        self.enter("r2")
        self.assertEqual(self.status(), "exited")
        self.ok("spawn", "--role", "implementer", "写", run="r1")

        err = self.refused("resume", f"{self.job}/r2", block="block:b1")

        self.assertIn("r3", err)
        self.assertEqual(self.status(), "exited")

    def test_send_to_an_interrupted_run_is_a_reply_in_the_same_round(self):
        self.enter("r2")
        self.enter_alive("r2")

        self.ok("send", "r2", "继续", run="r1")

        shown = self.json("show", "r2", run="r1")
        self.assertEqual((shown["status"], shown["round"]), ("running", 1))
        self.assertEqual(self.sent()[-1][0], "block:b1")

    def test_a_run_that_had_reported_keeps_its_verdict_when_resumed(self):
        self.enter("r2")
        self.ok("report", "done", run="r2", stdin="ok", cwd=self.dir_of("r2"))

        self.enter("r2")

        self.assertEqual(self.status(), "done")
        self.assertEqual(self.held(), [])

    def test_a_second_copy_is_refused_while_the_process_lives(self):
        self.enter_alive("r2")

        err = self.refused("resume", f"{self.job}/r2", block="block:b9")

        self.assertIn("还在运行", err)

    def test_a_closed_run_cannot_be_resumed(self):
        self.enter("r2")
        self.ok("close", "r2", run="r1")
        self.assertIn("close", self.refused("resume", f"{self.job}/r2", block="block:b1"))

    def test_resuming_in_another_pane_moves_the_run_there(self):
        self.enter("r2")
        self.enter_alive("r2", block="block:b7")

        self.ok("send", "r2", "继续", run="r1")

        self.assertEqual(self.json("show", "r2", run="r1")["block"], "block:b7")
        self.assertEqual(self.sent()[-1][0], "block:b7")

    def test_a_managed_run_cannot_resume_anything(self):
        self.assertIn("用户", self.refused("resume", f"{self.job}/r2", run="r1"))

    def test_resume_of_a_delegated_run_needs_a_pane(self):
        self.assertIn("Rex", self.refused("resume", f"{self.job}/r2", rex=False))


class ResumeReport(Case):
    """经 `infra` 启动时，把恢复命令报给终端（OSC 7577）。"""

    TOKEN = "t0ken-t0ken-t0ken-t0ken"

    def setUp(self):
        super().setUp()
        self.tty = self.tmp / "tty"
        self.term = {"OSC7577_TOKEN": self.TOKEN, "INFRA_AGENT_TTY": str(self.tty)}

    def reported(self):
        """终端收到的上报：（归属进程，命令，目录）。校验和不对就失败。"""
        found = []
        for body, mac in re.findall(r"\x1b\]7577;(.*?):mac=([0-9a-f]{64})\x1b\\", self.tty.read_text()):
            self.assertEqual(mac, hashlib.sha256(f"{body}:{self.TOKEN}".encode()).hexdigest())
            pairs = dict(p.split("=", 1) for p in body.split(":"))
            b64 = lambda s: base64.b64decode(s).decode()
            found.append((int(pairs["pid"]), [b64(a) for a in pairs["argv"].split(",")], b64(pairs["cwd"])))
        return found

    def test_the_main_run_reports_how_to_resume_it_under_the_infra_process(self):
        job = self.start_job(via_infra=True, extra=self.term)

        ((pid, argv, cwd),) = self.reported()
        launch = self.launches()[0]
        self.assertEqual(argv, ["infra", "agent", "resume", job])
        self.assertEqual(cwd, str(self.root))
        # 归属进程是留在原地的 infra，不是 harness 自己：Rex 只信任前者
        self.assertEqual(pid, launch["ppid"])
        self.assertNotEqual(pid, launch["pid"])

    def test_the_harness_does_not_get_the_token(self):
        self.start_job(via_infra=True, extra=self.term)
        self.assertFalse(self.launches()[0]["token"])

    def test_a_delegated_run_reports_its_own_number(self):
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "审", run="r1")

        self.enter("r2", via_infra=True, extra=self.term)

        ((_, argv, cwd),) = self.reported()
        self.assertEqual(argv, ["infra", "agent", "resume", f"{self.job}/r2"])
        self.assertEqual(cwd, str(self.dir_of("r2")))

    def test_nothing_is_reported_outside_a_terminal_that_supports_it(self):
        self.start_job(via_infra=True, extra={"INFRA_AGENT_TTY": str(self.tty)})
        self.assertFalse(self.tty.exists())

    def test_nothing_is_reported_when_not_started_through_infra(self):
        self.start_job(extra=self.term)
        self.assertFalse(self.tty.exists())


class Attention(Case):
    """running 的 Run 停下来等用户：hook 写下标记，wait 提示一次，show 一直显示。"""

    def setUp(self):
        super().setUp()
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "审", run="r1")

    def hook(self, reason, **who):
        who.setdefault("run", "r2")
        return self.ok("attention", reason, cwd=self.dir_of("r2"), **who)

    def test_wait_returns_when_a_run_stops_on_a_permission_prompt(self):
        waiting = self.start("wait", "r2", "--json", run="r1")
        self.hook("permission")

        out = json.loads(waiting.communicate(timeout=20)[0])

        self.assertEqual(out["changed"], [])
        (a,) = out["attention"]
        self.assertEqual((a["run"], a["reason"], a["block"]), ("r2", "permission", "block:b1"))

    def test_wait_tells_the_main_run_to_leave_the_prompt_to_the_user(self):
        self.hook("permission")
        out = self.ok("wait", "r2", run="r1").stdout
        self.assertIn("block:b1", out)
        self.assertIn("用户", out)

    def test_the_same_attention_is_only_announced_once(self):
        self.hook("failure")
        self.assertEqual(len(self.json("wait", "r2", run="r1")["attention"]), 1)

        again = self.json("wait", "r2", "--timeout", "0.2", run="r1")

        self.assertEqual(again, {"changed": [], "attention": [], "timeout": True})

    def test_show_keeps_showing_it_until_the_run_moves_on(self):
        self.hook("failure")
        self.json("wait", "r2", run="r1")
        self.assertIn("API 错误", self.ok("show", "r2", run="r1").stdout)

        self.hook("clear")

        self.assertNotIn("attention", self.json("show", "r2", run="r1"))

    def test_a_report_clears_it(self):
        self.hook("permission")
        self.ok("report", "done", run="r2", stdin="ok", cwd=self.dir_of("r2"))
        self.assertNotIn("attention", self.json("show", "r2", run="r1"))
        self.assertEqual(self.json("wait", "r2", run="r1")["attention"], [])

    def test_the_hook_does_nothing_outside_a_delegated_run(self):
        self.hook("permission", run="r1")
        self.hook("permission", run=None)
        self.assertNotIn("attention", self.json("show", "r2", run="r1"))


class GcRoot(Case):
    """Job 存活期间为它用到的 store 产物持有 GC root。"""

    def setUp(self):
        super().setUp()
        store = self.tmp / "store"
        store.mkdir()
        (store / "abc-agent-catalog.json").write_text(self.catalog.read_text())
        self.catalog = store / "abc-agent-catalog.json"
        self.nix = {"NIX_STORE_DIR": str(store)}
        self.link = lambda job: self.state / "host" / "hostA" / "gcroots" / job / "abc-agent-catalog.json"

    def test_a_job_roots_the_catalog_it_was_started_with_until_it_is_stopped(self):
        job = self.start_job(extra=self.nix)
        self.assertEqual(self.link(job).resolve(), self.catalog)

        self.ok("stop", job, extra=self.nix)

        self.assertFalse(self.link(job).is_symlink())

    def test_a_failing_gc_root_does_not_stop_the_run(self):
        p = self.ok("run", extra={**self.nix, "FAKE_NIX_STORE": "fail"})
        self.assertIn("GC root", p.stderr)
        self.assertEqual(len(self.launches()), 1)

    def test_a_catalog_outside_the_store_needs_no_root(self):
        job = self.start_job(extra={"NIX_STORE_DIR": str(self.tmp / "elsewhere")})
        self.assertFalse((self.state / "host" / "hostA" / "gcroots" / job).exists())


class Attach(Case):
    def setUp(self):
        super().setUp()
        self.start_job()
        self.ok("spawn", "--role", "reviewer", "审", run="r1")

    def test_attach_focuses_the_pane_of_a_delegated_run(self):
        self.ok("attach", "r2")
        self.assertEqual(self.rex_calls()[-1], ["focus", "-s", "block:b1", "block:b1"])

    def test_attach_is_refused_once_the_pane_is_gone(self):
        self.ok("close", "r2", "--force", run="r1")
        self.assertIn("没有 pane", self.refused("attach", "r2"))

    def test_attach_to_a_job_whose_main_run_is_gone_points_at_resume(self):
        self.assertIn("resume", self.refused("attach", self.job))

    def test_attach_is_for_the_user(self):
        self.assertIn("用户", self.refused("attach", "r2", run="r1"))

    def test_attach_is_refused_on_another_host(self):
        self.assertIn("hostA", self.refused("attach", f"{self.job}/r2", host="hostB", state=self.tmp / "b"))
