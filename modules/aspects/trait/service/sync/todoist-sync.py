# Notes 的 Task 笔记与 Todoist 一个项目之间的双向同步，跑一轮就退出。同步什么、为什么这样做见同目录
# todoist.nix 的开头；这里只写实现上读不出来的事。
#
#   todoist-sync             同步一轮
#   todoist-sync --dry-run   只打印将要做的事，两边都不写，也不更新本机状态
#   todoist-sync --confirm   闸触发后确认：列出待删的条目并放行，下一轮执行
#
# 只用标准库。@config@ 由 todoist.nix 在构建时换成 JSON；同目录的 todoist-sync-test.py 用假的 Todoist
# 接口跑这份代码。
#
# 一轮分三步，顺序是防误删的前提：
#   1. 只读：读全部笔记，读 Todoist，对每一对算出这一轮要做什么。不在活动列表里的任务逐个单独查询，
#      「它没了」只由这次查询的结果认定，不从「列表里没有」推断。
#   2. 过闸：要删的条目（两个方向合计）超过上限、或无界面 Sync 不健康时，在写任何东西之前停下。
#   3. 执行：一对出错不拖垮整轮，那一对的基准不动，下一轮重试。
#
# 本机状态 state.json 的 tasks 按 todoist_id 索引，每项是下面之一：
#   {"n": 笔记的样子, "r": Todoist 的样子}   上一轮结束时两边的值，三方对比的基准
#   {"detached": 原因}                        这一对已停止同步（笔记已归档）。留着这条记录，Todoist 里
#                                             还开着的任务才不会被当成新任务再建一篇笔记
#   {"skip": 原因}                            这一轮没法同步（重名、变成了子任务或重复任务），每轮重新判断；
#                                             记下原因只为了同一句提示不重复打印
# 删掉 state.json 不会造成重复：带 todoist_id 的笔记下一轮按「以笔记为准」重新对上。
#
# 对真实账号核对过的接口行为（文档没有明说）：GET /tasks/{id} 对已完成的任务返回带 checked 的对象；
# 引用还不存在的标签名时 Todoist 自动建标签。
# NOTE: 清掉截止日期用 due_string "no date" 是照旧接口的行为写的，还没对真实账号核对。
import datetime
import fcntl
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

CONFIG = json.loads(r"""@config@""")

VAULT = CONFIG["vault"]
TASK_DIR = os.path.join(VAULT, CONFIG["taskDir"])
ARCHIVE_DIR = os.path.join(VAULT, CONFIG["archiveDir"])
STATE_DIR = CONFIG["stateDir"]
STATE_FILE = os.path.join(STATE_DIR, "state.json")
GATE_FILE = os.path.join(STATE_DIR, "gate.json")
LABEL = CONFIG["label"]
PLACEHOLDER = "REPLACE_ME"
# 文件名里不能出现的字符：各平台文件系统的保留字符，加上会打断 wiki-link 的 # ^ [ ]
FORBIDDEN = r'[\\/:*?"<>|#^\[\]]'
FIELD_NAMES = {"title": "任务名", "state": "状态", "due": "截止日期"}

DRY = False
TOKEN = None
actions = []
failed = []


def act(text):
    actions.append(text)
    print(("[dry-run] " if DRY else "") + text)


def warn(text):
    print("注意：" + text)


# ── Todoist ───────────────────────────────────────────────────────────────────────────────────


class Missing(Exception):
    pass


def read_token():
    try:
        with open(CONFIG["tokenFile"]) as f:
            value = f.read().strip()
    except OSError as e:
        sys.exit(f"读不到 Todoist token（{CONFIG['tokenFile']}）：{e}")
    if not value or value == PLACEHOLDER:
        sys.exit("Todoist token 还是占位值，先按 todoist.nix 开头的说明把它写进密文再 switch")
    return value


def api(method, path, params=None, body=None):
    url = CONFIG["api"] + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    data = None if body is None else json.dumps(body).encode()
    for attempt in range(4):
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", "Bearer " + TOKEN)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read()
                return json.loads(raw) if raw else None
        except urllib.error.HTTPError as e:
            if e.code == 404:
                raise Missing(path)
            if e.code in (429, 500, 502, 503, 504) and attempt < 3:
                time.sleep(5 * (attempt + 1))
                continue
            detail = e.read().decode(errors="replace")[:300]
            raise RuntimeError(f"Todoist {method} {path} 返回 {e.code}：{detail}")
        except (urllib.error.URLError, OSError) as e:
            # 连接层面的失败（Tobimune 上偶发 Connection reset）。只重试读：写请求可能已经到了服务端，
            # 再发一次会建出重复的任务，留给下一轮按两边的实际状态处理。
            if method == "GET" and attempt < 3:
                time.sleep(5 * (attempt + 1))
                continue
            raise
    raise RuntimeError(f"Todoist {method} {path} 重试后仍失败")


def paged(path, params, key="results"):
    params = dict(params, limit=200)
    out = []
    while True:
        page = api("GET", path, params)
        out += page.get(key) or []
        cursor = page.get("next_cursor")
        if not cursor:
            return out
        params["cursor"] = cursor


def project_id():
    found = [
        p
        for p in paged("/projects", {})
        if p.get("name") == CONFIG["project"] and not p.get("is_deleted") and not p.get("is_archived")
    ]
    if len(found) != 1:
        sys.exit(f"Todoist 里名为 {CONFIG['project']} 的项目有 {len(found)} 个，需要正好一个")
    return found[0]["id"]


def recurring(task):
    return bool((task.get("due") or {}).get("is_recurring"))


def remote_view(task):
    due = task.get("due") or {}
    if task.get("checked"):
        state = "done"
    elif LABEL in (task.get("labels") or []):
        state = "active"
    else:
        state = "open"
    return {"title": task["content"], "state": state, "due": (due.get("date") or "")[:10]}


def completed_since(pid, since, now):
    """since 之后完成的任务。接口一次最多回看 3 个月，所以分段取，停多久都能补齐。"""
    fmt = "%Y-%m-%dT%H:%M:%SZ"
    out = {}
    end = now + datetime.timedelta(hours=1)
    while since < end:
        until = min(end, since + datetime.timedelta(days=80))
        params = {"since": since.strftime(fmt), "until": until.strftime(fmt), "project_id": pid}
        for t in paged("/tasks/completed/by_completion_date", params, key="items"):
            out[t["id"]] = dict(t, checked=True)
        since = until
    return out


# ── 笔记 ──────────────────────────────────────────────────────────────────────────────────────


def write_text(path, text):
    # 临时文件以 . 开头：Obsidian 和 Sync 都不看点文件，换名是原子的，别的进程读不到写了一半的笔记
    tmp = os.path.join(os.path.dirname(path), ".todoist-sync.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)


class Note:
    def __init__(self, path):
        self.path = path
        with open(path, encoding="utf-8") as f:
            self.text = f.read()
        self.ok = self.text.startswith("---\n") and "\n---" in self.text[3:]
        if self.ok:
            end = self.text.index("\n---", 3)
            self.front = self.text[4:end].split("\n") if end > 3 else []
            self.rest = self.text[end:]

    @property
    def title(self):
        return os.path.basename(self.path)[:-3]

    def get(self, key):
        for line in self.front:
            m = re.match(rf"{key}:\s*(.*?)\s*$", line)
            if m:
                return m.group(1).strip("\"'")
        return ""

    # 只动涉及的那一行，其余逐字节保留（与 Notes 的 Note State 插件做法一致）
    def set(self, key, value):
        for i, line in enumerate(self.front):
            if re.match(rf"{key}:", line):
                if value is None:
                    del self.front[i]
                else:
                    self.front[i] = f"{key}: {value}"
                return
        if value is not None:
            self.front.append(f"{key}: {value}")

    def save(self):
        if not DRY:
            write_text(self.path, "---\n" + "\n".join(self.front) + self.rest)

    def view(self):
        status = self.get("status")
        state = status if status in ("active", "done") else "open"
        return {"title": self.title, "state": state, "due": self.get("due")[:10]}


def markdown_files(directory):
    for root, dirs, files in os.walk(directory):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        for name in files:
            if name.endswith(".md") and not name.startswith("."):
                yield os.path.join(root, name)


def task_notes():
    out = []
    for path in markdown_files(TASK_DIR):
        note = Note(path)
        if note.ok and note.get("type") == "task":
            out.append(note)
    return out


def find_elsewhere(tids):
    """在 Task 目录之外按 todoist_id 找笔记：{id: 路径}。用来区分「归档了」和「删掉了」。"""
    found = {}
    if not tids:
        return found
    for path in markdown_files(VAULT):
        if path.startswith(TASK_DIR + os.sep):
            continue
        try:
            with open(path, encoding="utf-8") as f:
                head = f.read(4096)
        except (OSError, UnicodeDecodeError):
            continue
        if "todoist_id" not in head:
            continue
        note = Note(path)
        if note.ok and note.get("todoist_id") in tids:
            found[note.get("todoist_id")] = path
    return found


def today():
    return datetime.date.today().isoformat()


def filename_for(title):
    name = re.sub(FORBIDDEN, " ", title)
    name = re.sub(r"\s+", " ", name).strip().lstrip(".").rstrip(". ")[:100].strip()
    return name or "未命名任务"


def vault_names():
    """全库笔记名（小写）→ 路径。wiki-link 只写笔记名，所以重名按全库判断；
    不区分大小写，因为这个库也同步到大小写不敏感的文件系统上。"""
    return {os.path.basename(p)[:-3].lower(): p for p in markdown_files(VAULT)}


def obsidian_link(note_path):
    rel = os.path.relpath(note_path, VAULT)[:-3]
    return "obsidian://open?" + urllib.parse.urlencode(
        {"vault": CONFIG["vaultName"], "file": rel}, quote_via=urllib.parse.quote
    )


def rename_note(note, new):
    """在库外做 Obsidian 改名时做的事：改文件名，改正文的一级标题，改写全库指向它的 wiki-link。
    只认只写笔记名的链接（本库的写法）；带路径的链接和 .canvas 里的文件节点不处理。"""
    old = note.title
    act(f"笔记改名：{old} → {new}")
    if DRY:
        return
    new_path = os.path.join(os.path.dirname(note.path), new + ".md")
    link = re.compile(r"(!?\[\[)" + re.escape(old) + r"(?=[\]#|])", re.IGNORECASE)
    for path in markdown_files(VAULT):
        if path == note.path:
            continue
        try:
            with open(path, encoding="utf-8") as f:
                text = f.read()
        except (OSError, UnicodeDecodeError):
            continue
        changed = link.sub(lambda m: m.group(1) + new, text)
        if changed != text:
            write_text(path, changed)
    note.rest = link.sub(lambda m: m.group(1) + new, note.rest)
    note.rest = re.sub(r"^# " + re.escape(old) + r"[ \t]*$", "# " + new, note.rest, count=1, flags=re.MULTILINE)
    note.set("updated", today())
    os.rename(note.path, new_path)
    note.path = new_path
    note.save()


# ── 一对的同步 ────────────────────────────────────────────────────────────────────────────────


def push(tid, note, n, r, raw, field):
    """笔记 → Todoist。raw 是 Todoist 上的任务（已完成的任务不在活动列表里，此时为 None）。"""
    if field == "title":
        act(f"Todoist 改名：{r['title']} → {n['title']}")
        body = {"content": n["title"]}
        if raw and (raw.get("description") or "").startswith("obsidian://"):
            body["description"] = obsidian_link(note.path)
        if not DRY:
            api("POST", f"/tasks/{tid}", body=body)
    elif field == "due":
        act(f"Todoist 截止日期：{n['title']} → {n['due'] or '无'}")
        if not DRY:
            body = {"due_date": n["due"]} if n["due"] else {"due_string": "no date"}
            api("POST", f"/tasks/{tid}", body=body)
    else:
        act(f"Todoist 状态：{n['title']} → {n['state']}")
        if DRY:
            return
        if n["state"] == "done":
            api("POST", f"/tasks/{tid}/close")
            return
        if r["state"] == "done":
            api("POST", f"/tasks/{tid}/reopen")
            raw = api("GET", f"/tasks/{tid}")
        labels = [x for x in (raw.get("labels") or []) if x != LABEL]
        if n["state"] == "active":
            labels.append(LABEL)
        api("POST", f"/tasks/{tid}", body={"labels": labels})


def pull(note, n, r, field, names):
    """Todoist → 笔记。返回 False 表示这一项没传成（重名），基准保持原样。"""
    if field == "title":
        new = filename_for(r["title"])
        if new == n["title"]:
            return True
        clash = names.get(new.lower())
        if clash and clash != note.path:
            return False
        rename_note(note, new)
        names.pop(n["title"].lower(), None)
        names[new.lower()] = note.path
        return True
    if field == "due":
        act(f"笔记截止日期：{n['title']} → {r['due'] or '无'}")
        note.set("due", r["due"] or None)
    else:
        status = note.get("status")
        # Todoist 表达不了 paused：它那边是「未完成且没有标签」，与 todo 相同，所以 paused 不动
        new = {"done": "done", "active": "active"}.get(r["state"]) or (
            "todo" if status in ("active", "done") else status
        )
        if new == status:
            return True
        act(f"笔记状态：{n['title']} {status} → {new}")
        note.set("status", new)
        note.set("updated", today())
    note.save()
    return True


def sync_pair(tid, note, raw, r, base, names):
    """已关联的一对：逐字段三方对比，只有一边变了就传给另一边，两边都变以笔记为准。返回新的基准。"""
    n = note.view()
    r = dict(r)
    both_done = n["state"] == "done" and r["state"] == "done"
    # 完成的任务在 Todoist 里改不了：要在笔记一侧完成它时，先传任务名和日期，最后才关闭
    order = ("title", "due", "state") if n["state"] == "done" else ("state", "title", "due")
    clash = None
    for field in order:
        # 两边都已完成时不再传任务名和截止日期：差异留在基准里，任务重新打开后再传
        if field != "state" and both_done:
            n[field], r[field] = base["n"][field], base["r"][field]
            continue
        note_changed = n[field] != base["n"][field]
        remote_changed = r[field] != base["r"][field]
        if note_changed:
            if remote_changed and n[field] != r[field]:
                warn(f"「{n['title']}」的{FIELD_NAMES[field]}两边都改了，以笔记为准")
            if n[field] != r[field]:
                push(tid, note, n, r, raw, field)
            r[field] = n[field]
        elif remote_changed and n[field] != r[field]:
            if not pull(note, n, r, field, names):
                # 重名：不改名，基准里留着旧名，所以每轮都会再试；同一个名字只提示一次
                if base.get("clash") != r["title"]:
                    warn(f"Todoist 里把「{n['title']}」改成了「{r['title']}」，库里已有同名笔记，没有改名")
                clash = r["title"]
                r[field] = base["r"][field]
                continue
            if not DRY:
                n[field] = note.view()[field]
                if n[field] != r[field]:
                    # 任务名里有文件名不允许的字符：替换后的名字作为笔记一侧的修改传回去
                    push(tid, note, n, r, raw, field)
                    r[field] = n[field]
    out = {"n": n, "r": r}
    if clash:
        out["clash"] = clash
    return out


def create_note(task, r, names):
    name = filename_for(r["title"])
    if name.lower() in names:
        return None
    path = os.path.join(TASK_DIR, name + ".md")
    act(f"新建笔记：{name}")
    lines = [
        "---",
        "type: task",
        f"status: {'active' if r['state'] == 'active' else 'todo'}",
        "scope: work",
        f"created: {today()}",
        f"updated: {today()}",
        "project: ",
        "area: ",
    ]
    if r["due"]:
        lines.append(f"due: {r['due']}")
    lines += [f"todoist_id: {task['id']}", "intake: raw", "---", "", f"# {name}", ""]
    if task.get("description"):
        lines += [task["description"], ""]
    if not DRY:
        write_text(path, "\n".join(lines))
    names[name.lower()] = path
    n = dict(r, title=name)
    if name != r["title"]:
        act(f"Todoist 改名：{r['title']} → {name}")
        if not DRY:
            api("POST", f"/tasks/{task['id']}", body={"content": name})
    return {"n": n, "r": dict(n)}


def create_remote(note, pid):
    n = note.view()
    act(f"新建 Todoist 任务：{n['title']}" + ("（已完成）" if n["state"] == "done" else ""))
    if DRY:
        return None, None
    body = {"content": n["title"], "project_id": pid, "description": obsidian_link(note.path)}
    if n["due"]:
        body["due_date"] = n["due"]
    if n["state"] == "active":
        body["labels"] = [LABEL]
    task = api("POST", "/tasks", body=body)
    # 先把 id 写回笔记再做别的：这一步之后中断，下一轮靠 id 认得出来，不会重复建
    note.set("todoist_id", task["id"])
    note.save()
    if n["state"] == "done":
        api("POST", f"/tasks/{task['id']}/close")
    return task["id"], {"n": n, "r": dict(n)}


# ── 一轮 ──────────────────────────────────────────────────────────────────────────────────────


def lookup(tid, pid, base, completed):
    """不在活动列表里的任务现在是什么情况：("view", 样子) / ("gone", 原因) / ("skip", 原因)。"""
    if tid in completed:
        return "view", remote_view(completed[tid])
    try:
        task = api("GET", f"/tasks/{tid}")
    except Missing:
        # 上一轮就是完成的任务：完成的任务可能查不到，不当成删除（完成后再被删的任务因此留着笔记）
        if base and base.get("r", {}).get("state") == "done":
            return "view", base["r"]
        return "gone", "在 Todoist 里已删除"
    if task.get("is_deleted"):
        return "gone", "在 Todoist 里已删除"
    if task.get("project_id") != pid:
        return "gone", f"已移出 {CONFIG['project']} 项目"
    if task.get("checked"):
        return "view", remote_view(task)
    if task.get("parent_id"):
        return "skip", "在 Todoist 里变成了子任务"
    if recurring(task):
        return "skip", "在 Todoist 里变成了重复任务"
    return "view", remote_view(task)


def sync_healthy():
    unit = CONFIG.get("syncUnit")
    if not unit:
        return True
    return subprocess.run(["systemctl", "--user", "is-active", "--quiet", unit]).returncode == 0


def load_json(path, default):
    if os.path.exists(path):
        with open(path) as f:
            return json.load(f)
    return default


def save_json(path, value):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(value, f, ensure_ascii=False, indent=1)
    os.replace(tmp, path)


def skip(tasks, tid, title, reason):
    if (tasks.get(tid) or {}).get("skip") != reason:
        warn(f"「{title}」{reason}，暂不同步")
    tasks[tid] = {"skip": reason}


def run():
    state = load_json(STATE_FILE, {"tasks": {}, "last": None})
    tasks = state["tasks"]

    # ── 1. 只读 ──
    pid = project_id()
    active, ignored = {}, set()
    for t in paged("/tasks", {"project_id": pid}):
        if t.get("parent_id") or recurring(t):
            ignored.add(t["id"])
        else:
            active[t["id"]] = t

    now = datetime.datetime.now(datetime.timezone.utc)
    since = now - datetime.timedelta(days=80)
    if state.get("last"):
        since = datetime.datetime.fromisoformat(state["last"]) - datetime.timedelta(days=1)
    completed = completed_since(pid, since, now)

    by_id, unlinked, duplicated = {}, [], set()
    for note in task_notes():
        tid = note.get("todoist_id")
        if not tid:
            unlinked.append(note)
        elif tid in by_id:
            duplicated.add(tid)
            warn(f"两篇笔记带同一个 todoist_id {tid}，都不同步：{by_id[tid].path}、{note.path}")
        else:
            by_id[tid] = note

    pairs = []  # (id, 笔记, Todoist 上的任务或 None, Todoist 的样子)
    drop_notes = []  # (id, 笔记, 原因)：Todoist 那边没了，删笔记
    for tid, note in by_id.items():
        if tid in duplicated:
            continue
        if tid in active:
            pairs.append((tid, note, active[tid], remote_view(active[tid])))
            continue
        kind, value = lookup(tid, pid, tasks.get(tid), completed)
        if kind == "view":
            pairs.append((tid, note, None, value))
        elif kind == "gone":
            drop_notes.append((tid, note, value))
        else:
            skip(tasks, tid, note.title, value)

    # 状态里有、Task 目录里没有的：全库找得到是归档（或挪了位置），找不到才是删除
    missing = [tid for tid, base in tasks.items() if tid not in by_id and "n" in base]
    elsewhere = find_elsewhere(set(missing))
    drop_remote = []  # (id, 名字)：笔记被删，删 Todoist 任务
    for tid in missing:
        title = (tasks[tid].get("n") or {}).get("title") or tid
        if tid in elsewhere:
            path = elsewhere[tid]
            archived = path.startswith(ARCHIVE_DIR + os.sep)
            print(f"「{title}」{'已归档' if archived else '移到了 ' + os.path.relpath(path, VAULT)}，这一对停止同步")
            if archived and Note(path).get("status") != "done":
                warn(f"归档的 Task「{title}」不是 done（Notes 的规则要求归档前先完成），Todoist 里的任务没有动")
            tasks[tid] = {"detached": "已归档" if archived else "移出了 Task 目录"}
        elif tid in active or tid in ignored or tid in completed:
            drop_remote.append((tid, title))
        else:
            kind, _ = lookup(tid, pid, None, completed)
            if kind == "gone":
                del tasks[tid]  # 两边都没了
            else:
                drop_remote.append((tid, title))

    # ── 2. 过闸 ──
    healthy = sync_healthy()
    deletions = [("笔记", tid, note.title) for tid, note, _ in drop_notes] + [
        ("Todoist 任务", tid, title) for tid, title in drop_remote
    ]
    if deletions and not healthy:
        warn(f"无界面 Sync（{CONFIG['syncUnit']}）没有在运行，这一轮不执行删除（{len(deletions)} 项）")
        drop_notes, drop_remote = [], []
    elif len(deletions) > CONFIG["deleteLimit"]:
        ids = sorted(tid for _, tid, _ in deletions)
        gate = load_json(GATE_FILE, {})
        if gate.get("confirmed") and set(ids) <= set(gate.get("ids", [])):
            print(f"已确认：执行 {len(deletions)} 项删除")
        else:
            if not DRY:
                save_json(GATE_FILE, {"ids": ids, "items": [f"{k}：{t}" for k, _, t in deletions], "confirmed": False})
            lines = "\n".join(f"  删除{k}：{t}" for k, _, t in deletions)
            raise Gate(
                f"这一轮要删除 {len(deletions)} 项，超过上限 {CONFIG['deleteLimit']}，整轮暂停，两边都没有改动：\n{lines}\n"
                "确认无误后运行 infra service confirm todoist，下一轮执行；否则先查清原因（Sync 是否正常）。"
            )
    if not DRY and os.path.exists(GATE_FILE) and (healthy or not deletions):
        os.remove(GATE_FILE)

    # ── 3. 执行 ──
    names = vault_names()

    for tid, note, reason in drop_notes:
        act(f"删除笔记：{note.title}（{reason}）")
        if not DRY:
            os.remove(note.path)
        names.pop(note.title.lower(), None)
        tasks.pop(tid, None)

    for tid, title in drop_remote:
        act(f"删除 Todoist 任务：{title}（笔记已删除）")
        try:
            if not DRY:
                try:
                    api("DELETE", f"/tasks/{tid}")
                except Missing:
                    pass
            tasks.pop(tid, None)
            active.pop(tid, None)  # 否则下面会把刚删掉的任务当成新任务建回笔记
        except RuntimeError as e:
            failed.append(title)
            warn(f"「{title}」没删成：{e}")
            active.pop(tid, None)

    for tid, note, raw, r in pairs:
        base = tasks.get(tid)
        if not base or "n" not in base:
            # 本机没有这一对的基准（状态目录丢了、笔记从归档挪回来了）：把 Todoist 的现状当基准，
            # 于是两边不一样的地方都算笔记一侧的修改，以笔记为准
            base = {"n": dict(r, title=filename_for(r["title"])), "r": r}
        try:
            tasks[tid] = sync_pair(tid, note, raw, r, base, names)
        except (Missing, RuntimeError, OSError) as e:
            failed.append(note.title)
            warn(f"「{note.title}」这一轮没同步成：{e}")

    for tid, raw in active.items():
        if tid in by_id or "detached" in tasks.get(tid, {}):
            continue
        if tid in tasks and "skip" not in tasks[tid]:
            continue
        try:
            base = create_note(raw, remote_view(raw), names)
        except (RuntimeError, OSError) as e:
            failed.append(raw["content"])
            warn(f"「{raw['content']}」没建成笔记：{e}")
            continue
        if base:
            tasks[tid] = base
        else:
            skip(tasks, tid, raw["content"], "与库里已有的笔记重名，没有建笔记（在 Todoist 里改个名字）")

    for note in unlinked:
        try:
            tid, base = create_remote(note, pid)
        except (RuntimeError, OSError) as e:
            failed.append(note.title)
            warn(f"「{note.title}」没建成 Todoist 任务：{e}")
            continue
        if tid:
            tasks[tid] = base

    if not DRY:
        state["last"] = now.isoformat()
        save_json(STATE_FILE, state)


class Gate(Exception):
    pass


def confirm():
    gate = load_json(GATE_FILE, None)
    if not gate:
        print("现在没有等待确认的删除")
        return
    print("下一轮将执行这些删除（之后新出现的不在放行范围内）：")
    for item in gate["items"]:
        print("  " + item)
    save_json(GATE_FILE, dict(gate, confirmed=True))


def main(argv):
    global DRY
    DRY = "--dry-run" in argv
    del actions[:], failed[:]
    os.makedirs(STATE_DIR, exist_ok=True)
    if "--confirm" in argv:
        confirm()
        return 0
    with open(os.path.join(STATE_DIR, "lock"), "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("另一轮同步正在运行，这一轮跳过")
            return 0
        return locked_round()


def locked_round():
    global TOKEN
    if not os.path.isdir(TASK_DIR):
        print(f"找不到 Task 目录：{TASK_DIR}")
        return 1
    TOKEN = read_token()
    try:
        run()
    except Gate as e:
        print(e)
        return 3
    except Missing as e:
        print(f"同步失败：Todoist 上不存在 {e}")
        return 1
    except (RuntimeError, urllib.error.URLError, OSError) as e:
        print(f"同步失败：{e}")
        return 1
    if failed:
        print(f"完成：{len(actions)} 项改动，{len(failed)} 项没成功")
        return 1
    print(f"完成：{len(actions)} 项改动" + ("（dry-run，未执行）" if DRY else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
