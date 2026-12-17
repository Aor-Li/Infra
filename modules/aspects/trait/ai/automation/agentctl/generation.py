"""Root 中跨协议稳定的 current 与 lock。其余控制数据按启动时捕获的代号定位。

换代：current 指定这个 Root 当前使用的代。协议不兼容时重置整代，旧 meta 和任务材料留在各自的目录。
  协议编号  agentctl 里手写的一个整数。改了 meta 的布局、结构化回报的格式、状态机，或程序与 Role 双方都依赖
            的约定时加一；无关的 switch（Role 的提示词、harness 表、账号）不变。单测里固定一份 meta 和回报
            的样例，格式变了而编号没变就失败；状态机另配一个行为样例（blocked → send → done）。样例拦不住
            「改了样例却忘了加号」和程序与 Role 共同约定的变化，这两样靠评审。构建的哈希另记进 Job 记录，
            只供排查。
            同一编号下新程序直接接着用这一代：启动和 resume 一律用当前 generation 重新渲染 Role，已经在
            运行的 Run 继续用启动时的版本。现有的按 Job 持有 catalog 的 GC root 照旧：活着的 Claude 还会
            调用启动时 settings 里引用的 hook。
  不兼容    current 的协议编号和程序的不同时，对这个 Root 会写 meta 的动作一律拒绝并提示重置；harness 的
            hook 静默不写；show 只给出 current 的内容和任务材料的路径。switch 和重置是两个时刻：switch 之后
            新程序拒绝操作不兼容的这一代，仍认得它的旧程序（别的主机上的、已经在跑的）照常工作，直到
            current 被替换。
  失效      Job 所属的代号已经不是 current 的（被重置过，协议可能相同）：显式 show 只给「它属于已失效的
            那一代」、旧材料的路径，以及标明是当前这一代的建立主机和时刻——连续重置过几次时，current 只
            记得最后一次，不能当成这个 Job 失效的原因；归属主机上可以 stop，只清本机登记和 GC root，不碰 Root；不带编号的
            resume 不选它；其余动作拒绝。清理时要挡住已经读了旧登记的会话 hook 把登记写回来。--bare 在
            Root 上本来就没有 meta，它的本机登记另带标记，不会因为「没有代号」被当成第 5 片的遗留登记。
  代号      每建一代取一个不复用的代号：同一协议重置两次、回滚到旧构建都不会复用。进程启动时拿到所属的
            代号（记进本机登记和受管环境的变量，Rex 的恢复命令能还原出它，cc-claude 的启动器一并透传），
            meta 的路径一律按这个代号拼，不按 current 现读——否则旧的 wait 到下一轮就会写进新一代。每次进
            这一代的锁都核对 current 仍是这一代，不是就停下并说明。更新只写已经存在的代目录，不顺手建出
            父目录：被换掉的一代不会被晚到的写入重建。重置不拿旧代的锁。
  重置      `infra agent reset`，只限用户，受管 Run 内调用被拒绝；协议编号相同时也能用。
            预览只给跨协议读得出来的东西：Root、当前代号与协议编号、这一代由哪台主机何时建立、任务材料
            的目录，以及「这一代的所有 Job 都将失效，包括其它主机上的；仍在运行的进程不会因此停下」。不逐个
            列 Job：新程序读不懂旧代的 meta，粒度本来也是整代。确认后在 lock 内复核代号未变（确认期间
            别人已经换过代，这次确认作废），完整建好新一代再原子替换 current：替换之前退出，旧代照常可用；
            替换之后退出，新代已经可用。旧代目录原样保留，不删、不改名。保证的是新一代不被旧代的晚到动作
            写到。旧代目录在重置之后仍可能变化，运行中的 harness 进程也可能继续改工作区。归属主机
            离线或重装时也能重置。
  接续      重置之后新开 Job，不沿用原编号：会话、委派关系、轮次和护栏计数本来都重新开始，旧代的晚到动作
            （叶子晚写的回报、Rex 晚到的 resume、容器退出时的清理）也碰不到新执行的对象。
            run --continue-from <旧 Job> 把旧材料的位置和阅读顺序写入 Main Run 的初始输入，新产出写入
            新 Job 的目录。旧目录在旧进程退出之前仍可能变化，要固定内容就先复制一份。换代之后对话续不上，
            所以运行协议要求进度落在任务材料里，不能只留在对话里。
  第一次部署 第 5 片的程序不认识 current，照旧在 Root 顶层写旧文件，新的锁约束不了它。做法是先收尾、再一起
            switch：旧程序还在时把要正常结束的 Job stop 掉；共用这个 Root 的主机全部 switch 之后再用新版本，
            否则旧程序之后仍能开 Job。switch 只换掉之后调用的程序，已经启动的旧进程不会因此停下。
            建第一代时，Root 顶层还有旧的 task.json、或 occupancy/ 里有登记，就拒绝并列出这些登记写着的
            Job 编号和主机；只读这两样判断有没有，不清理也不改写。已经 switch 了才发现的：新程序的 stop
            只清本机登记、不碰 Root，解不开这项拒绝，提示里写明；由用户核实旧进程都已不在之后带 --force，
            它只越过这一项检查。这项检查发现不了从没委派过的旧 Main Run，也发现不了已经没有占用、进程却
            还活着的 Job。
            旧的 <job>/ 目录整份留给人看，新版本不从中恢复执行状态。本机状态目录里旧格式（没有代号）的
            登记只允许 stop：只清本机登记和 GC root，不碰 Root。
"""
import time
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

from . import store
from .context import Refused

PROTOCOL = 3


def current(root):
    return store.read(Path(root) / ".infra-agent/current")


def describe(record):
    if not record:
        return "找不到 current"
    created = datetime.fromtimestamp(record["created"], timezone.utc).isoformat(timespec="seconds")
    return f"代号 {record['generation']}，协议 {record['protocol']}，由 {record['host']} 于 {created} 建立"


def meta(job):
    return Path(job["root"]) / ".infra-agent/meta" / job["generation"]


def replace(root, host):
    """调用方持有跨协议锁。发布 current 之前，新代已经完整，旧代始终保留。"""
    base = Path(root) / ".infra-agent"
    parent = base / "meta"
    parent.mkdir(exist_ok=True)
    while True:
        token = uuid.uuid4().hex
        directory = parent / token
        try:
            directory.mkdir()
            break
        except FileExistsError:
            continue
    for name in ("jobs", "occupancy"):
        (directory / name).mkdir()
    (directory / "lock").touch(exist_ok=False)
    (base / "jobs").mkdir(exist_ok=True)
    record = {"generation": token, "protocol": PROTOCOL, "host": host, "created": time.time()}
    store.write(base / "current", record)
    return record


def first(root, host, force=False):
    base = Path(root) / ".infra-agent"
    with store.locked(base, "lock"):
        record = current(root)
        if record is None:
            reservations = [p for p in [base / "task.json", *(base / "occupancy").glob("*.json")] if p.is_file()]
            if reservations and not force:
                owners = []
                for path in reservations:
                    old = store.read(path)
                    owners.append(f"{path.name}：Job {old.get('job')}，主机 {old.get('host')}")
                raise Refused("发现第 5 片的登记：" + "；".join(owners)
                              + "。新程序的 stop 只清本机登记。请核实旧进程都已退出、共用 Root 的主机"
                                "均已 switch，再用 run --force 建立第一代。")
            record = replace(root, host)
        if record["protocol"] != PROTOCOL:
            raise Refused(f"Root {root} 的协议编号是 {record['protocol']}，请先执行 infra agent reset。")
        return record["generation"]


def status(job):
    if job.get("bare"):
        return "bare", None
    if not job.get("generation"):
        return "legacy", None
    record = current(job["root"])
    if not record:
        return "unavailable", None
    if record["generation"] != job["generation"]:
        return "obsolete", record
    if record["protocol"] != PROTOCOL:
        return "incompatible", record
    return "current", record


def check(job):
    state, _ = status(job)
    if state == "unavailable":
        raise Refused("无法读取 Root 的 current，请确认工作区的挂载。")
    if state in ("obsolete", "legacy"):
        raise Refused("这个 Job 属于已经失效的一代。")
    if state == "incompatible":
        raise Refused("这一代的协议与程序不兼容，请执行 infra agent reset。")


@contextmanager
def locked(job, *, shared=False):
    check(job)
    with store.locked(meta(job), "lock", shared=shared):
        check(job)
        yield
