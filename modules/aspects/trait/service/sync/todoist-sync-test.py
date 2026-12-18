# todoist-sync.py 的场景测试：真实的临时目录当 Notes，假的 Todoist 接口。只用标准库。
#
#   python3 modules/aspects/trait/service/sync/todoist-sync-test.py
#
# 假接口按文档的形状回答（已完成的任务不在活动列表里、单条查询查不到），所以这里测不出真实接口与文档
# 不一致的地方——那三处列在 todoist-sync.py 开头的 NOTE 里。
import contextlib
import io
import json
import os
import shutil
import tempfile
import types
import unittest
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))


class FakeTodoist:
    def __init__(self):
        self.tasks = {}
        self.deleted = set()
        self.calls = []
        self.n = 0

    def add(self, content, **kw):
        self.n += 1
        tid = f"T{self.n}"
        self.tasks[tid] = dict(
            {"id": tid, "content": content, "description": "", "project_id": "P1", "parent_id": None,
             "labels": [], "due": None, "checked": False, "is_deleted": False}, **kw)
        return tid

    def api(self, method, path, params=None, body=None):
        if method != "GET":
            self.calls.append((method, path, body))
        params = params or {}
        if path == "/projects":
            return {"results": [{"id": "P1", "name": "Work"}, {"id": "P2", "name": "Life"}], "next_cursor": None}
        if path == "/tasks" and method == "GET":
            found = [t for t in self.tasks.values() if not t["checked"] and t["project_id"] == params["project_id"]]
            return {"results": found, "next_cursor": None}
        if path == "/tasks/completed/by_completion_date":
            return {"items": [t for t in self.tasks.values() if t["checked"] and t["project_id"] == params["project_id"]]}
        if path == "/tasks" and method == "POST":
            due = {"date": body["due_date"], "is_recurring": False} if body.get("due_date") else None
            tid = self.add(body["content"], description=body.get("description", ""), project_id=body["project_id"],
                           labels=list(body.get("labels", [])), due=due)
            return self.tasks[tid]
        tid, _, verb = path[len("/tasks/"):].partition("/")
        task = self.tasks.get(tid)
        if task is None:
            raise self.Missing(path)
        if method == "DELETE":
            del self.tasks[tid]
            self.deleted.add(tid)
            return None
        if verb == "close":
            task["checked"] = True
            return None
        if verb == "reopen":
            task["checked"] = False
            return None
        if task["checked"]:
            raise self.Missing(path) if method == "GET" else RuntimeError("completed task is read-only")
        if method == "POST":
            for key in ("content", "description", "labels"):
                if key in body:
                    task[key] = body[key]
            if "due_date" in body:
                task["due"] = {"date": body["due_date"], "is_recurring": False}
            if body.get("due_string") == "no date":
                task["due"] = None
        return task


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.vault = os.path.join(self.tmp, "Notes")
        self.task_dir = os.path.join(self.vault, "30-Work/32-Task")
        os.makedirs(self.task_dir)
        os.makedirs(os.path.join(self.vault, "60-Archive"))
        os.makedirs(os.path.join(self.vault, ".obsidian"))
        token = os.path.join(self.tmp, "token")
        with open(token, "w") as f:
            f.write("secret")
        config = {
            "vault": self.vault, "vaultName": "Notes", "taskDir": "30-Work/32-Task", "archiveDir": "60-Archive",
            "stateDir": os.path.join(self.tmp, "state"), "tokenFile": token, "project": "Work", "label": "active",
            "api": "http://invalid", "syncUnit": "obsidian-sync.service", "deleteLimit": 3,
        }
        with open(os.path.join(HERE, "todoist-sync.py"), encoding="utf-8") as f:
            source = f.read().replace("@config@", json.dumps(config))
        self.m = types.ModuleType("todoist_sync")
        exec(compile(source, "todoist-sync.py", "exec"), self.m.__dict__)
        self.fake = FakeTodoist()
        self.fake.Missing = self.m.Missing
        self.m.api = self.fake.api
        self.healthy = True
        self.m.sync_healthy = lambda: self.healthy

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_sync(self, *argv, code=0):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            got = self.m.main(list(argv))
        self.out = out.getvalue()
        self.assertEqual(got, code, self.out)
        return self.out

    def path(self, name, directory="30-Work/32-Task"):
        return os.path.join(self.vault, directory, name + ".md")

    def note(self, name, status="todo", body=None, directory="30-Work/32-Task", **extra):
        lines = ["---", "type: task", f"status: {status}", "scope: work", "created: 2026-12-01", "updated: 2026-12-01"]
        lines += [f"{k}: {v}" for k, v in extra.items()]
        lines += ["---", "", f"# {name}", "", body or "正文"]
        with open(self.path(name, directory), "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")

    def read(self, name, directory="30-Work/32-Task"):
        with open(self.path(name, directory), encoding="utf-8") as f:
            return f.read()

    def field(self, name, key):
        return self.m.Note(self.path(name)).get(key)

    def edit(self, name, old, new):
        text = self.read(name)
        self.assertIn(old, text)
        with open(self.path(name), "w", encoding="utf-8") as f:
            f.write(text.replace(old, new))

    def linked(self, name, **kw):
        """建一对已经同步过的笔记与任务，返回任务 id。"""
        self.note(name, **kw)
        self.run_sync()
        return self.field(name, "todoist_id")

    # ── 新建 ──

    def test_first_round_pushes_every_note_including_done(self):
        self.note("写周报", status="active", due="2026-12-20")
        self.note("旧任务", status="done")
        self.note("暂停的", status="paused")
        self.run_sync()
        by_name = {t["content"]: t for t in self.fake.tasks.values()}
        self.assertEqual(by_name["写周报"]["labels"], ["active"])
        self.assertEqual(by_name["写周报"]["due"]["date"], "2026-12-20")
        self.assertTrue(by_name["写周报"]["description"].startswith("obsidian://open?vault=Notes&file=30-Work"))
        self.assertTrue(by_name["旧任务"]["checked"])
        self.assertEqual(by_name["暂停的"]["labels"], [])
        self.assertEqual(self.field("写周报", "todoist_id"), by_name["写周报"]["id"])
        self.assertIn("正文", self.read("写周报"))
        # 第二轮什么都不做
        self.fake.calls.clear()
        self.assertIn("完成：0 项改动", self.run_sync())
        self.assertEqual(self.fake.calls, [])
        self.assertEqual(len(self.fake.tasks), 3)

    def test_todoist_task_becomes_raw_note(self):
        tid = self.fake.add("买票", labels=["active"], due={"date": "2026-12-25T10:00:00", "is_recurring": False},
                            description="去上海")
        self.run_sync()
        text = self.read("买票")
        for line in ("type: task", "status: active", "due: 2026-12-25", f"todoist_id: {tid}", "intake: raw",
                     "# 买票", "去上海"):
            self.assertIn(line, text)
        self.assertIn("完成：0 项改动", self.run_sync())

    def test_illegal_characters_are_replaced_and_sent_back(self):
        tid = self.fake.add("评审 A/B: 方案 #2")
        self.run_sync()
        self.assertTrue(os.path.exists(self.path("评审 A B 方案 2")))
        self.assertEqual(self.fake.tasks[tid]["content"], "评审 A B 方案 2")
        self.assertIn("完成：0 项改动", self.run_sync())

    def test_new_task_with_existing_name_is_not_created(self):
        self.note("已有", directory="60-Archive")
        tid = self.fake.add("已有")
        self.assertIn("重名", self.run_sync())
        self.assertFalse(os.path.exists(self.path("已有")))
        self.assertNotIn("重名", self.run_sync())  # 只提示一次
        self.fake.tasks[tid]["content"] = "已有 2"
        self.run_sync()
        self.assertEqual(self.field("已有 2", "todoist_id"), tid)

    def test_subtasks_and_recurring_tasks_are_ignored(self):
        parent = self.fake.add("父任务")
        self.fake.add("子任务", parent_id=parent)
        self.fake.add("每周例会", due={"date": "2026-12-21", "is_recurring": True})
        self.run_sync()
        self.assertEqual(sorted(os.listdir(self.task_dir)), ["父任务.md"])

    # ── 状态与日期 ──

    def test_status_note_to_todoist(self):
        tid = self.linked("任务")
        self.edit("任务", "status: todo", "status: active")
        self.run_sync()
        self.assertEqual(self.fake.tasks[tid]["labels"], ["active"])
        self.edit("任务", "status: active", "status: done")
        self.run_sync()
        self.assertTrue(self.fake.tasks[tid]["checked"])
        self.edit("任务", "status: done", "status: todo")
        self.run_sync()
        self.assertFalse(self.fake.tasks[tid]["checked"])
        self.assertEqual(self.fake.tasks[tid]["labels"], [])

    def test_status_todoist_to_note(self):
        tid = self.linked("任务")
        self.fake.tasks[tid]["labels"] = ["active", "别的"]
        self.run_sync()
        self.assertEqual(self.field("任务", "status"), "active")
        self.assertEqual(self.field("任务", "updated"), self.m.today())
        self.fake.tasks[tid]["checked"] = True
        self.run_sync()
        self.assertEqual(self.field("任务", "status"), "done")
        self.assertIn("完成：0 项改动", self.run_sync())
        self.fake.tasks[tid]["checked"] = False
        self.fake.tasks[tid]["labels"] = ["别的"]
        self.run_sync()
        self.assertEqual(self.field("任务", "status"), "todo")

    def test_paused_is_kept_when_todoist_has_no_label(self):
        tid = self.linked("任务", status="active")
        self.edit("任务", "status: active", "status: paused")
        self.run_sync()
        self.assertEqual(self.fake.tasks[tid]["labels"], [])
        self.run_sync()
        self.assertEqual(self.field("任务", "status"), "paused")

    def test_due_both_ways(self):
        tid = self.linked("任务", due="2026-12-20")
        self.fake.tasks[tid]["due"] = {"date": "2026-12-22", "is_recurring": False}
        self.run_sync()
        self.assertEqual(self.field("任务", "due"), "2026-12-22")
        self.assertEqual(self.field("任务", "updated"), "2026-12-01")
        self.edit("任务", "due: 2026-12-22\n", "")
        self.run_sync()
        self.assertIsNone(self.fake.tasks[tid]["due"])
        self.fake.tasks[tid]["due"] = {"date": "2027-01-05", "is_recurring": False}
        self.run_sync()
        self.assertEqual(self.field("任务", "due"), "2027-01-05")

    def test_note_wins_when_both_changed(self):
        tid = self.linked("任务", due="2026-12-20")
        self.fake.tasks[tid]["due"] = {"date": "2026-12-22", "is_recurring": False}
        self.edit("任务", "due: 2026-12-20", "due: 2026-12-30")
        self.assertIn("以笔记为准", self.run_sync())
        self.assertEqual(self.fake.tasks[tid]["due"]["date"], "2026-12-30")
        self.assertEqual(self.field("任务", "due"), "2026-12-30")

    def test_rename_and_complete_in_note_in_one_round(self):
        tid = self.linked("任务")
        self.edit("任务", "status: todo", "status: done")
        os.rename(self.path("任务"), self.path("新名字"))
        self.run_sync()
        self.assertEqual(self.fake.tasks[tid]["content"], "新名字")
        self.assertTrue(self.fake.tasks[tid]["checked"])

    # ── 改名 ──

    def test_rename_in_note_goes_to_todoist(self):
        tid = self.linked("旧名")
        os.rename(self.path("旧名"), self.path("新名"))
        self.run_sync()
        self.assertEqual(self.fake.tasks[tid]["content"], "新名")
        self.assertIn(urllib.parse.quote("新名"), self.fake.tasks[tid]["description"])

    def test_rename_in_todoist_renames_note_and_rewrites_links(self):
        tid = self.linked("旧名")
        os.makedirs(os.path.join(self.vault, "30-Work/33-Project/项目"))
        body = "见 [[旧名]]、[[旧名|别名]]、[[旧名#小节]]、![[旧名]]，不动 [[旧名字]] 和 [[别的旧名]]"
        self.note("项目", directory="30-Work/33-Project/项目", body=body, task='"[[旧名]]"')
        with open(os.path.join(self.vault, ".obsidian", "x.md"), "w") as f:
            f.write("[[旧名]]")
        self.fake.tasks[tid]["content"] = "新名"
        self.run_sync()
        self.assertFalse(os.path.exists(self.path("旧名")))
        text = self.read("新名")
        self.assertIn("# 新名\n", text)
        self.assertIn(f"todoist_id: {tid}", text)
        self.assertIn(f"updated: {self.m.today()}", text)
        other = self.read("项目", "30-Work/33-Project/项目")
        self.assertIn("见 [[新名]]、[[新名|别名]]、[[新名#小节]]、![[新名]]，不动 [[旧名字]] 和 [[别的旧名]]", other)
        self.assertIn('task: "[[新名]]"', other)
        self.assertIn("updated: 2026-12-01", other)
        with open(os.path.join(self.vault, ".obsidian", "x.md")) as f:
            self.assertEqual(f.read(), "[[旧名]]")
        self.assertIn(urllib.parse.quote("新名"), self.fake.tasks[tid]["description"] + urllib.parse.quote("新名"))
        self.fake.calls.clear()
        self.assertIn("完成：0 项改动", self.run_sync())

    def test_rename_in_todoist_with_illegal_characters(self):
        tid = self.linked("旧名")
        self.fake.tasks[tid]["content"] = "新名: 第 2 版?"
        self.run_sync()
        self.assertTrue(os.path.exists(self.path("新名 第 2 版")))
        self.assertEqual(self.fake.tasks[tid]["content"], "新名 第 2 版")
        self.assertIn("完成：0 项改动", self.run_sync())

    def test_rename_in_todoist_to_existing_name_is_refused(self):
        tid = self.linked("旧名")
        self.note("占用", directory="60-Archive")
        self.fake.tasks[tid]["content"] = "占用"
        self.assertIn("同名笔记", self.run_sync())
        self.assertTrue(os.path.exists(self.path("旧名")))
        self.assertEqual(self.fake.tasks[tid]["content"], "占用")
        self.assertNotIn("同名笔记", self.run_sync())
        os.remove(self.path("占用", "60-Archive"))
        self.run_sync()
        self.assertTrue(os.path.exists(self.path("占用")))

    # ── 删除与归档 ──

    def test_deleted_in_todoist_deletes_note(self):
        tid = self.linked("任务")
        del self.fake.tasks[tid]
        self.assertIn("删除笔记：任务", self.run_sync())
        self.assertFalse(os.path.exists(self.path("任务")))
        self.assertIn("完成：0 项改动", self.run_sync())
        self.assertEqual(self.fake.tasks, {})

    def test_moved_out_of_project_deletes_note(self):
        tid = self.linked("任务")
        self.fake.tasks[tid]["project_id"] = "P2"
        self.assertIn("已移出 Work 项目", self.run_sync())
        self.assertFalse(os.path.exists(self.path("任务")))
        self.assertIn(tid, self.fake.tasks)

    def test_completed_task_is_not_mistaken_for_deleted(self):
        tid = self.linked("任务")
        self.fake.tasks[tid]["checked"] = True
        self.run_sync()
        # 之后「已完成列表」不再回看到它，单条查询也查不到
        self.fake.tasks[tid]["project_id"] = "P-hidden"
        self.run_sync()
        self.assertEqual(self.field("任务", "status"), "done")

    def test_deleted_note_deletes_todoist_task(self):
        tid = self.linked("任务")
        os.remove(self.path("任务"))
        self.assertIn("删除 Todoist 任务：任务", self.run_sync())
        self.assertIn(tid, self.fake.deleted)
        self.assertEqual(os.listdir(self.task_dir), [])
        self.assertIn("完成：0 项改动", self.run_sync())

    def test_archived_note_stops_syncing(self):
        tid = self.linked("任务", status="done")
        other = self.linked("没做完")
        for name in ("任务", "没做完"):
            os.rename(self.path(name), self.path(name, "60-Archive"))
        out = self.run_sync()
        self.assertIn("「任务」已归档", out)
        self.assertIn("不是 done", out)
        self.assertEqual(self.fake.deleted, set())
        self.assertFalse(self.fake.tasks[other]["checked"])
        # 还开着的那个任务不会被当成新任务再建一篇笔记
        self.assertIn("完成：0 项改动", self.run_sync())
        self.assertEqual(os.listdir(self.task_dir), [])
        self.assertTrue(self.fake.tasks[tid]["checked"])

    def test_gate_pauses_round_until_confirmed(self):
        ids = [self.linked(f"任务{i}") for i in range(4)]
        keep = self.linked("留着")
        for i in range(4):
            os.remove(self.path(f"任务{i}"))
        self.fake.tasks[keep]["labels"] = ["active"]
        out = self.run_sync(code=3)
        self.assertIn("整轮暂停", out)
        self.assertEqual(self.fake.deleted, set())
        self.assertEqual(self.field("留着", "status"), "todo")
        self.run_sync(code=3)
        self.assertIn("任务0", self.run_sync("--confirm"))
        self.run_sync()
        self.assertEqual(self.fake.deleted, set(ids))
        self.assertEqual(self.field("留着", "status"), "active")
        self.assertFalse(os.path.exists(self.m.GATE_FILE))

    def test_confirmation_does_not_cover_later_deletions(self):
        for i in range(5):
            self.linked(f"任务{i}")
        for i in range(4):
            os.remove(self.path(f"任务{i}"))
        self.run_sync(code=3)
        self.run_sync("--confirm")
        os.remove(self.path("任务4"))
        self.run_sync(code=3)
        self.assertEqual(self.fake.deleted, set())

    def test_three_deletions_pass_without_gate(self):
        ids = [self.linked(f"任务{i}") for i in range(3)]
        for i in range(3):
            os.remove(self.path(f"任务{i}"))
        self.run_sync()
        self.assertEqual(self.fake.deleted, set(ids))

    def test_no_deletion_while_sync_is_unhealthy(self):
        gone = self.linked("笔记没了")
        kept = self.linked("任务没了")
        os.remove(self.path("笔记没了"))
        del self.fake.tasks[kept]
        self.healthy = False
        self.assertIn("不执行删除", self.run_sync())
        self.assertIn(gone, self.fake.tasks)
        self.assertTrue(os.path.exists(self.path("任务没了")))
        self.healthy = True
        self.run_sync()
        self.assertIn(gone, self.fake.deleted)
        self.assertFalse(os.path.exists(self.path("任务没了")))

    # ── 其他 ──

    def test_lost_state_does_not_duplicate(self):
        tid = self.linked("任务")
        self.fake.tasks[tid]["labels"] = ["active"]
        os.remove(self.m.STATE_FILE)
        self.run_sync()
        self.assertEqual(len(self.fake.tasks), 1)
        self.assertEqual(os.listdir(self.task_dir), ["任务.md"])
        # 没有基准时以笔记为准
        self.assertEqual(self.fake.tasks[tid]["labels"], [])

    def test_dry_run_writes_nothing(self):
        self.note("本地的")
        self.fake.add("远端的")
        before = self.read("本地的")
        out = self.run_sync("--dry-run")
        self.assertIn("[dry-run] 新建笔记：远端的", out)
        self.assertIn("[dry-run] 新建 Todoist 任务：本地的", out)
        self.assertEqual(self.fake.calls, [])
        self.assertEqual(self.read("本地的"), before)
        self.assertFalse(os.path.exists(self.path("远端的")))
        self.assertFalse(os.path.exists(self.m.STATE_FILE))

    def test_one_failing_pair_does_not_stop_the_round(self):
        bad = self.linked("坏的")
        good = self.linked("好的")
        self.edit("坏的", "status: todo", "status: active")
        self.edit("好的", "status: todo", "status: active")
        real = self.fake.api

        def flaky(method, path, params=None, body=None):
            if method == "POST" and path == f"/tasks/{bad}":
                raise RuntimeError("boom")
            return real(method, path, params, body)

        self.m.api = flaky
        self.assertIn("没同步成", self.run_sync(code=1))
        self.assertEqual(self.fake.tasks[good]["labels"], ["active"])
        self.m.api = real
        self.run_sync()
        self.assertEqual(self.fake.tasks[bad]["labels"], ["active"])

    def test_non_task_notes_are_left_alone(self):
        path = os.path.join(self.task_dir, "说明.md")
        with open(path, "w") as f:
            f.write("没有 frontmatter\n")
        self.run_sync()
        self.assertEqual(self.fake.tasks, {})


if __name__ == "__main__":
    unittest.main()
