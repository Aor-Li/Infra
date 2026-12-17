"""任务材料在 jobs/<job>/，程序使用的 manifest、journal 和 Run 状态在 meta/<代号>/jobs/<job>/。

meta 与任务材料：Root 下的记录按「程序会不会读回来做判断」分成两类。
  meta      支撑框架流程的数据：Job 摘要与状态、Run 状态、占用登记、锁、委派关系、journal、manifest、审阅的
            重叠标记、HEAD 快照、会话编号、attention、结构化回报。只在同一个协议编号内有效，格式随协议
            演进，不做跨协议的兼容。
  任务材料  和框架无关、和任务相关的记录：spec、issues、map、证据、各 Run 的笔记与进度、回报正文。程序只写
            或原样展示，从不解析；换代时原样保留，给接续的 Job 和人阅读。程序一旦要从某样东西里得出
            「已回报、可释放、可再发一轮」之类的结论，它就是 meta。
  <Root>/.infra-agent/lock          跨协议不变的锁：只保护 current 的读改写和第一代的建立
  <Root>/.infra-agent/current       协议编号、代号、这一代由哪台主机何时建立；整份原子替换
  <Root>/.infra-agent/meta/<代号>/   这一代的控制状态，含这一代自己的锁（各模块所说的「Root 的锁」）
  <Root>/.infra-agent/jobs/<job>/   任务材料；runs/<run>/ 是该 Run 的可写目录（只读 Run 的启动目录，r1 是
                                    Main Run 的），另放一个本代专用的结构化回报文件
Root 之内跨协议要保持不变的只有三样：lock 的位置、current 的格式、任务材料的目录位置。Root 之外，状态目录
外层的 Root 登记处、Job 占号和它们的锁也要跨协议稳定，见 jobs.py。第 5 片的文件
（.lock、task.json、occupancy/、<job>/）不在这些名字里，原地不动，见 generation.py 的「第一次部署」。

名额与暂停

一个 Root 最多一个执行中的非只读 Job，跨 Job 的保护就是这一条：
  非只读    Main Run 的 Role 有写权限。只读 Role 的 Job 和 --bare 不占名额，也不受这条限制。
  执行中    既没有 paused 也没有 stopped；Main Run 的进程不在了仍然算。别的主机启动的 Job 同样占名额。
  状态      active / paused / stopped 只以这一代 meta 里的 Job 摘要为准，在这一代的锁内检查并写入。本机登记只放
            进程号、会话编号这类本机才有意义的东西——hook 和启动都会把它整份重写。只有归属主机能改状态，
            别的主机只指出该去哪台机器。run 取得名额之后启动失败，把名额放掉。
  检查      run 和 unpause 在名额被占时拒绝，指出是哪个 Job、什么 Role、哪台主机，并给出 pause 和 stop
            的命令（别的主机上的指出归属主机）。不占名额的 run 只列出这个 Root 下已有的 Job，照常启动。
  pause     用户和该 Job 的 Main Run 都能调用，Main Run 的进程不在时也可以。两个前提，不满足就拒绝，不设
            --force：没有 Run 持有占用登记（列出是哪几支挡着，逐支 close）；工作区干净（判据同委派写之前
            的检查，提示先提交或 stash）。同时记下各仓的 HEAD。
            暂停期间这个 Job 的 spawn 和 send 被拒绝；需要取得占用登记的接回也被拒绝，pane 里留一句
            「unpause 之后再 resume」，之后要手动接回或 close 重新委派（Rex 对一条恢复记录只试一次）。
            不需要占用的接回照常：回报过的 Run、Main Run 本身，状态不变。
            Main Run 自己不改项目文件只靠协议：pause 的输出写明「继续之前不要再改项目文件」，由别处调用
            而它的 pane 还活着时把这句话发进去——这不代表它正在执行的命令已经停下。说明随动作送达，所以
            没有委派权的写 Role（直接启动的 implementer）也收得到。
            paused 不随进程变化：Rex 重启接回之后仍是 paused。
  unpause   调用者同 pause，做和 run 相同的名额检查；输出暂停期间各仓 HEAD 的变化并要求先核对。它和 resume
            没有先后要求（由别处调用而 Main Run 还在运行时，提示同样发进它的 pane）：Main Run 不在时 unpause 只改状态、占上名额；resume 一个 paused 的 Job 把对话接回、
            仍是 paused，并提示继续工作前执行 unpause。resume 保持原义（把进程接回来），不兼任取消暂停；
            stopped 的拒绝；不带编号而候选不止一个时要求给出编号。
  unlock    只清除本代占用登记；名额随 Job 状态保留。归属
            主机离线、它的 Job 占着名额时，别的主机放掉名额的办法是整代重置（见 generation.py）：不设只放掉
            一个 Job 的终态，否则原主机回来后会有两个能写的 Job。
  并存      只读的 Job 和执行中的写 Job 并存时，它的审阅标注「期间同一个 Root 有执行中的写 Job」：写的一方
            改了文件还没提交时，HEAD 和轮次都看不出来。标注是锁内写下的、不撤销的重叠标记，不从当前状态
            现算：只读 Job 启动时已有执行中的写 Job，或者它未 stop 期间有写 Job 执行 run 或 unpause，就
            记上——写的一方之后又 pause 了，标注也还在。直接启动的 reviewer（r1 没有轮次）按启动到 stop
            这一段算。
  范围      这条保证的是受管控制动作的名额，和程序观察到的仓库变化。--bare 默认有写权限却不占名额，和日常
            的 claude、codex 一样，它的写入归不到任何 Job。
典型用法：Job1 做到一半，提交或 stash 后 pause → 同一个 Root 里 run 出 Job2 修它依赖的问题 → Job2 stop 或
pause → Job1 unpause，按输出核对：HEAD 已被 Job2 推进，此前的审阅标为过期。历史回报不改写，Job1 暂停前的
回报记的仍是当时那一轮的 HEAD 变化。
同时进行的并行开发仍然用各自的 worktree，每个是一个 Root。需要并行的开发仓用 bare 布局（`infra repo clone`）：
worktree 是项目目录下的子目录，记录在各自的 .infra-agent/ 里；一般的仓的一份检出同一时间只有一个写的 Job。
worktree 的路径不能落在另一个 Root 之内（feat/a 和 feat/b 共用一个普通的父目录不算）：外层只要还留着
.infra-agent/，哪怕 Job 都 stop 了，内层也会被嵌套检查拒绝。info/exclude 在 worktree 之间是共用的一份
（bare 布局下是 .bare/info/exclude），各自在顶层匹配 /.infra-agent/；锁、HEAD 对比、干净检查都经
`git -C` 查询，不要求工作区里的 .git 是目录。
"""
import subprocess
import time
from pathlib import Path

from . import generation, repos, store
from .context import Refused

DIR = ".infra-agent"


def agent_dir(root):
    return Path(root) / DIR


def job_dir(job):
    return agent_dir(job["root"]) / "jobs" / job["job"]


def manifest_path(job):
    return generation.meta(job) / "jobs" / job["job"] / "manifest.json"


def manifest(job):
    return store.read(manifest_path(job), {})


def journal(job, event, **data):
    store.append(
        manifest_path(job).with_name("journal.jsonl"),
        {"time": time.time(), "event": event, **data},
    )


def all_in_generation(job):
    return [m for path in sorted((generation.meta(job) / "jobs").glob("*/manifest.json"))
            if (m := store.read(path)) is not None]


def require_slot(job, host):
    for other in all_in_generation(job):
        if other["job"] != job.get("job") and other["access"] == "write" and other["status"] == "active":
            where = f"请到 {other['host']} 执行 " if other["host"] != host else "请先执行 "
            ident = other["job"]
            raise Refused(f"写 Job 名额由 {ident}（Role {other['role']}，主机 {other['host']}）持有。"
                          f"{where}infra agent pause {ident} 或 infra agent stop {ident}。")


def mark_write_overlap(job):
    """调用方持有代锁。在只读 Job 的有效期内记录与写 Job 的重叠。"""
    for other in all_in_generation(job):
        if other["access"] == "read" and other["status"] != "stopped" and not other.get("write_overlap"):
            other["write_overlap"] = True
            store.write(manifest_path(other), other)


def status(job):
    return job.get("status") if job.get("bare") else manifest(job).get("status")


def require_active(job):
    state = status(job)
    if state == "paused":
        raise Refused(f"Job {job['job']} 已暂停，请先执行 infra agent unpause {job['job']}。")
    if state != "active":
        raise Refused(f"Job {job['job']} 已停止，请重新执行 infra agent run。")


def ensure(job, access):
    """在代锁内初始化新 Job。jobs.new_id 已经独占创建材料目录。"""
    manifest_path(job).parent.mkdir()
    (manifest_path(job).parent / "runs").mkdir()
    (job_dir(job) / "runs").mkdir()
    (job_dir(job) / "runs/r1").mkdir()
    summary = {
        "job": job["job"], "host": job["host"], "root": job["root"],
        "harness": job["harness"], "role": job["role"], "session": job["session"],
        "generation": job["generation"], "status": "active", "access": access,
        "workdir": job["workdir"], "created": job["created"],
    }
    if access == "read":
        summary["review_start"] = repos.snapshot(job["root"])
        summary["write_overlap"] = any(
            other["access"] == "write" and other["status"] == "active" for other in all_in_generation(job)
        )
    store.write(manifest_path(job), summary)
    journal(job, "job-recorded")


def _git_exclude(root):
    p = subprocess.run(
        ["git", "-C", str(root), "rev-parse", "--git-path", "info/exclude"],
        capture_output=True, text=True,
    )
    if p.returncode != 0:
        return  # Root 不在 git 仓里
    exclude = (root / p.stdout.strip()).resolve()
    line = f"/{DIR}/"
    lines = exclude.read_text().splitlines() if exclude.exists() else []
    if line not in lines:
        exclude.parent.mkdir(parents=True, exist_ok=True)
        with open(exclude, "a") as f:
            f.write(line + "\n")
