"""infra net 的运行时控制：经 mihomo 外部控制器查看 Clash 分流状态、测速、切换节点。

    infra net status          总览：各分流线的当前出口、订阅状态、连通性（会先测一轮延迟）
    infra net status -n       总览，但不重新测速（用 mihomo 上次的结果）
    infra net fix             网络不好用时一键修：update，再 tune 所有分流线，最后显示总览
    infra net pick [组]       用 fzf 选择某个分组的出口；不带组名先选组
    infra net tune [线]       按需给分流线调出口（不带线名则全部），只在当前出口不通或明显更差时才换：
                                国内 / 国外 / AI  逐个候选实测该线的目标站；默认的自动组可用就用它，
                                                  不可用时钉到实测最好的候选（AI 只会在 AI 自动与
                                                  AI 备用之间选，其余候选可能从香港出去，不自动选）
                                TurboAI           实测 philoai.xyz，国外明显快过直连才走国外，否则直连
                                                  （ssh 网关经 ssh-direct 绕开 Clash，不受这条线影响）
    infra net update          重新拉取所有订阅；直连拉不下来的，依次借各订阅的节点重试

这里只做运行时控制，不改 Verge 的配置文件。把 Verge 收敛到仓库配置是 clash 这个能力自己的事
（`infra net setup`，实现在 trait/network/proxy）；总览顶部的「待应用变更」提示也向它要。

分组结构由 trait/network/proxy/clash-script.js 决定；这里只认组名，不重复定义策略。
"""

import concurrent.futures as cf
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

import yaml

# clash 的控制接口（aor.control.clash），构建时注入；下面带 @…@ 的都是
CONTROLLER_CONFIG = "@controllerConfig@"  # mihomo 的配置文件：控制器地址与 secret
CONVERGE = "@converge@"  # clash 的收敛程序
TEST_URL = "@testUrl@"
# AI 线的健康检查，与分流脚本用的是同一组值（mihomo 按 URL 字符串区分测速记录）：
# 不带 key 访问 Anthropic API，连得上时返回 401。分辨不了地区（香港节点也返回 401）
AI_TEST = "@aiTestUrl@"
AI_EXPECT = "@aiTestExpect@"
AI_TIMEOUT = 5000  # 毫秒，见 retest_groups
# AI 线的真实出口地区：claude.ai 落在 AI 线（GEOSITE category-ai-!cn），Cloudflare 的 trace 回显出口 loc。
# 节点名不可靠——机场会把 AI 流量另行转发（实测 Forest 的香港节点访问 claude.ai 从美国出去）
AI_TRACE = "https://claude.ai/cdn-cgi/trace"
AI_BLOCKED_LOC = {"HK", "MO", "CN", "RU"}  # 与 clash-script.js 的 AI_BLOCKED 一致
ROUTE = "@subscriptionRoute@"  # mihomo 拉订阅走的组
LINES = json.loads("""@lines@""")  # 分流线，顺序即展示顺序
# 按 HTTP 实测连通性的分流线 → (目标 URL, 期望状态码)。顺序即 tune 的顺序：TurboAI 的候选里有
# 「国外」，要等它先调好。philoai.xyz 未登录时 302 到飞书登录页，不限状态码
HTTP_LINES = {
    "国内": ("https://www.baidu.com", None),
    "国外": (TEST_URL, None),
    "AI": (AI_TEST, AI_EXPECT),
    "TurboAI": ("https://philoai.xyz", None),
}
if set(HTTP_LINES) != set(LINES):  # 分流线改过名，下面几张按名字写的表没跟上
    sys.exit(f"infra net: 分流线 {LINES} 与 netctl.py 里的 HTTP_LINES 对不上，改 trait/cli/net/netctl.py。")
# tune 按实测速度选的线：别的候选明显快过默认候选才用别的，差不多就回到默认。其余线的默认候选
# 是自动组（或国内的 DIRECT），通就用它；TurboAI 的默认 DIRECT 不会容灾，直连跨境慢时也「通」
# （gitlab 实测 15–30 KiB/s），只看通不通会一直停在直连
BY_SPEED = {"TurboAI"}
# tune 只会自动切到这些候选（不在表里的线不限）。AI 备用是清单里标了 ai: true 的订阅，出口实测过；
# AI 的其余候选（国外、各订阅）可能从香港出去，测速又分辨不了地区，只能由你用 `infra net pick AI` 手动选
TUNE_ONLY = {"AI": ["AI 自动", "AI 备用"]}
# 总览里另测 ssh 登录的分流线 → ssh 别名（来自对应 home entity 的 provides.ssh，经 SOPS 解密）。
# 只展示不调：TurboAI-gw 经 ssh-direct 绕开 Clash，出口选什么都影响不到它
GATEWAY_SSH = {"TurboAI": "TurboAI-gw"}
SSH = "/usr/bin/ssh"  # activation 的 PATH 里没有 ssh

TTY = sys.stdout.isatty()


def c(code, s):
    return f"\033[{code}m{s}\033[0m" if TTY and code else s


def delay_seg(d, good=200, slow=500, fail="超时"):
    """毫秒 → (文本, 颜色)：1 秒以上写成 1.9s。"""
    if not d:
        return fail, "31"
    return (f"{d}ms" if d < 1000 else f"{d / 1000:.1f}s"), "32" if d < good else "33" if d < slow else "31"


def fmt_delay(d, good=200, slow=500, fail="超时"):
    text, code = delay_seg(d, good, slow, fail)
    return c(code, text)


# ---------------------------------------------------------------- 排版
#
# 终端里按显示宽度对齐：CJK 占两格，ANSI 转义不占格。可截断的单元格写成 [(文本, 颜色)] 段落，
# 先按纯文本截断再上色，免得把转义序列截成两半。

ANSI = re.compile(r"\033\[[0-9;]*m")
OK, BAD, NA = c("32", "✓"), c("31", "✗"), c("2", "·")


def width(s):
    w = 0
    for ch in ANSI.sub("", s):
        if unicodedata.combining(ch) or ch in "‍️":
            continue
        w += 2 if unicodedata.east_asian_width(ch) in "WF" else 1
    return w


def pad(s, w, right=False):
    gap = " " * max(0, w - width(s))
    return gap + s if right else s + gap


def seg_width(segs):
    return sum(width(t) for t, _ in segs)


def clip(segs, maxw):
    """拼接 [(文本, 颜色)]，超过 maxw 时截断并以 … 结尾。"""
    if seg_width(segs) <= maxw:
        return "".join(c(code, t) for t, code in segs)
    out, room = [], maxw - 1
    for t, code in segs:
        keep = ""
        for ch in t:
            if width(keep + ch) > room:
                break
            keep += ch
        room -= width(keep)
        out.append(c(code, keep))
        if keep != t:
            break
    return "".join(out) + "…"


def term_width():
    return shutil.get_terminal_size((100, 24)).columns


def table(rows, right=(), flex=None, maxw=None):
    """对齐成若干行文本。单元格是字符串或段落；right 里的列右对齐；总宽超过 maxw 时截断 flex 列。"""
    def cw(cell):
        return seg_width(cell) if isinstance(cell, list) else width(cell)

    ncol = max(len(r) for r in rows)
    widths = [max((cw(r[i]) for r in rows if i < len(r)), default=0) for i in range(ncol)]
    if flex is not None and maxw:
        over = sum(widths) + 2 * (ncol - 1) - maxw
        if over > 0:
            widths[flex] = max(8, widths[flex] - over)
    out = []
    for r in rows:
        cells = [
            pad(clip(cell, widths[i]) if isinstance(cell, list) else cell, widths[i], i in right)
            for i, cell in enumerate(r)
        ]
        out.append("  ".join(cells).rstrip())
    return out


def box(title, lines, inner=0):
    """圆角框：╭─ 标题 ─╮ … ╰─╯。lines 的宽度由调用方控制在 term_width() - 4 以内；
    inner 给定时至少撑到这么宽，用来让上下几个框对齐。"""
    inner = max([width(ln) for ln in lines] + [width(title) + 1, inner])
    print(c("2", "╭─ ") + c("1", title) + c("2", " " + "─" * (inner - width(title) - 1) + "╮"))
    for ln in lines:
        print(c("2", "│ ") + pad(ln, inner) + c("2", " │"))
    print(c("2", "╰" + "─" * (inner + 2) + "╯"))


def hops(names):
    """出口链的展示段落：中间的分组变暗，末端的节点正常显示。"""
    names = [{"DIRECT": "直连", "REJECT": "拒绝"}.get(n, short(n)) for n in names]
    segs = []
    for i, n in enumerate(names):
        last = i == len(names) - 1
        segs.append((n, None if last else "2"))
        if not last:
            segs.append((" › ", "2"))
    return segs


def warn(msg):
    print(c("33", f" ! {msg}"))


def die(msg):
    print(c("31", f"infra net: {msg}"), file=sys.stderr)
    sys.exit(1)


# ---------------------------------------------------------------- mihomo API


class Api:
    def __init__(self):
        path = CONTROLLER_CONFIG
        if "INFRA_NET_CONTROLLER" in os.environ:  # 调试用：指向另一个 mihomo 实例
            conf = {
                "external-controller": os.environ["INFRA_NET_CONTROLLER"],
                "secret": os.environ.get("INFRA_NET_SECRET", ""),
            }
        else:
            try:
                with open(path) as f:
                    conf = yaml.safe_load(f) or {}
            except OSError:
                die(f"读不到 {path}，Clash Verge 装了吗？")
        ctl = conf.get("external-controller") or ""
        if not ctl:
            die(
                "Clash Verge 没开外部控制器：设置 → Clash 设置 → 外部控制 打开"
                "（默认 127.0.0.1:9097），再重试。"
            )
        if ctl.startswith(":"):
            ctl = "127.0.0.1" + ctl
        self.base = f"http://{ctl.replace('0.0.0.0', '127.0.0.1')}"
        self.secret = conf.get("secret") or ""
        # 控制器在本机，别让环境里的 http_proxy 把请求绕回 Clash
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def call(self, method, path, body=None, timeout=15):
        req = urllib.request.Request(
            self.base + path,
            method=method,
            data=json.dumps(body).encode() if body is not None else None,
            headers={"Authorization": f"Bearer {self.secret}"},
        )
        try:
            with self.opener.open(req, timeout=timeout) as r:
                data = r.read()
        except urllib.error.HTTPError as e:
            if e.code == 401:
                die("控制器鉴权失败：clash-verge.yaml 里的 secret 与运行中的不一致。")
            raise
        except urllib.error.URLError as e:
            die(f"连不上 mihomo 控制器 {self.base}（{e.reason}），Clash Verge 在运行吗？")
        return json.loads(data) if data else None

    def proxies(self):
        """分组与内置出口（/proxies）加上各订阅的节点——后者只出现在 /providers/proxies。"""
        out = self.call("GET", "/proxies")["proxies"]
        for p in self.providers().values():
            for node in p.get("proxies") or []:
                out.setdefault(node["name"], node)
        return out

    def providers(self):
        return self.call("GET", "/providers/proxies")["providers"]

    def group_delay(self, group, url=TEST_URL, expected=None, timeout_ms=3000):
        """url / expected 要与组自己的健康检查一致，测完 mihomo 才会按新结果重选。"""
        q = urllib.parse.urlencode(
            {"url": url, "timeout": timeout_ms, **({"expected": expected} if expected else {})}
        )
        try:
            return self.call(
                "GET", f"/group/{urllib.parse.quote(group)}/delay?{q}", timeout=30
            )
        except urllib.error.HTTPError:
            return {}  # 整组全挂时 mihomo 返回 503

    def delay(self, name, url, expected=None, timeout_ms=5000):
        q = urllib.parse.urlencode(
            {"url": url, "timeout": timeout_ms, **({"expected": expected} if expected else {})}
        )
        try:
            r = self.call("GET", f"/proxies/{urllib.parse.quote(name)}/delay?{q}")
            return r.get("delay")
        except urllib.error.HTTPError:
            return None

    def select(self, group, name):
        self.call("PUT", f"/proxies/{urllib.parse.quote(group)}", {"name": name})

    def ai_exit(self):
        """AI 线当前的出口地区（如 US），测不出来时为 None。显式经 Clash 的代理端口访问，
        不依赖本机开没开 TUN / 系统代理；请求按规则落在 AI 线。"""
        try:
            conf = self.call("GET", "/configs") or {}
            port = conf.get("mixed-port") or conf.get("port")
            if not port:
                return None
            proxy = f"http://127.0.0.1:{port}"
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({"http": proxy, "https": proxy}))
            with opener.open(AI_TRACE, timeout=8) as r:
                text = r.read().decode()
        except (OSError, ValueError):
            return None
        return dict(ln.split("=", 1) for ln in text.splitlines() if "=" in ln).get("loc")


def last_delay(p):
    h = p.get("history") or []
    return h[-1]["delay"] if h else None


def short(name):
    """JMS-1265282@c12s1.portablesubmarines.com:7396 → c12s1:7396"""
    return re.sub(r"^JMS-\d+@([^.]+)\.[^:]+", r"\1", name)


def progress(on, what="测速"):
    if TTY:
        print(c("2", f" {what}中…") + "\r" if on else "\r\033[K", end="", flush=True)


def chain(proxies, name):
    """沿 now 一路展开到具体节点：国外 → 自动容灾 → Forest 自动 → 🇯🇵 JP-…"""
    out = [name]
    while True:
        p = proxies.get(out[-1]) or {}
        nxt = p.get("now")
        if not nxt or nxt in out:
            return out
        out.append(nxt)


def subs(proxies):
    """当前配置里的订阅分组（Forest / JMS …），由 setup 生成的结构推出来。"""
    fallback = proxies.get("自动容灾") or {}
    return [n.removesuffix(" 自动") for n in fallback.get("all", [])]


def provider_key(group):
    """订阅分组名 → provider 名（mihomo 里两者不能重名，见 clash-script.js）。
    与 trait/network/proxy/clash-converge.py 的同名函数一致。"""
    return group.lower()


def clash_state():
    """clash 一侧的收敛状态：{hint: 待应用变更的一行提示或 None, summary: 汇总订阅的名字或 None}。"""
    r = subprocess.run([CONVERGE, "--state"], stdout=subprocess.PIPE, text=True)
    if r.returncode:
        sys.exit(r.returncode)  # 原因它已经写到 stderr
    return json.loads(r.stdout)


# ---------------------------------------------------------------- 命令


def cmd_status(api, retest=True):
    state = clash_state()
    hint = state["hint"]
    proxies = api.proxies()
    if not all(line in proxies for line in LINES):
        if hint:  # 脚本还是旧的（分流线改过名），提示里已经让执行 setup
            warn(hint)
            die("当前分流结构与仓库不一致，执行 `infra net setup`。")
        summary = state["summary"] or "汇总订阅"
        die(f"当前激活的不是汇总订阅，没有分流结构：在 Clash Verge 里选中 {summary}"
            "（deep link 导入新订阅后 Verge 可能自动切到了它），或执行 `infra net setup`。")
    names = subs(proxies)
    if hint:
        warn(hint)

    if retest:
        retest_groups(api, proxies)
        proxies = api.proxies()

    # 连通性：分流线逐条实测（经 mihomo 的出口），GATEWAY_SSH 另测真实 ssh 登录，AI 另查真实出口地区
    progress(True, "实测各分流线")
    with cf.ThreadPoolExecutor() as ex:
        futs = {k: ex.submit(api.delay, k, u, e) for k, (u, e) in HTTP_LINES.items()}
        ssh_futs = {k: ex.submit(probe_ssh, h) for k, h in GATEWAY_SSH.items()}
        loc_fut = ex.submit(api.ai_exit)
        reach = {k: f.result() for k, f in futs.items()}
        ssh_res = {k: f.result() for k, f in ssh_futs.items()}
        loc = loc_fut.result()
    progress(False)

    maxw = term_width() - 4
    rows, broken, gw_down = [], [], []
    for line in LINES:
        ms = reach[line]
        ok = bool(ms)
        target = re.sub(r"^(www|api)\.", "", HTTP_LINES[line][0].split("/")[2])
        val, extra = fmt_delay(ms), ""
        if line in GATEWAY_SSH and ssh_res[line][0] is not None:
            gw_ok, via, gw_ms = ssh_res[line]
            extra = c("2", f"ssh {GATEWAY_SSH[line]}（{via}）") + " " + fmt_delay(gw_ms, 3000, 6000, "失败")
            if not gw_ok:
                gw_down.append(f"ssh {GATEWAY_SSH[line]}（{via}）")
        if line == "AI":
            extra = c("31" if loc in AI_BLOCKED_LOC else "2", f"出口 {loc or '?'}")
            ok = ok and loc not in AI_BLOCKED_LOC
        if ok is False:
            broken.append(line)
        mark = NA if ok is None else OK if ok else BAD
        rows.append([f"{mark} {c('1', line)}", hops(chain(proxies, line)[1:]), c("2", target), val, extra])
    line_box = table(rows, right={3}, flex=1, maxw=maxw)

    provs = api.providers()
    rows, tops = [], []
    for n in names:
        p = provs.get(provider_key(n)) or {}
        nodes = p.get("proxies") or []
        alive = sorted((d, x["name"]) for x in nodes if (d := last_delay(x)))
        rows.append([
            c("1", n),
            c("32" if alive else "31", f"{len(alive)}/{len(nodes)}") + c("2", " 可用"),
            *sub_info(p),
        ])
        top = []
        for d, nm in alive[:3]:
            if top:
                top.append(("  ·  ", "2"))
            top += [(short(nm) + " ", "2"), delay_seg(d)]
        tops.append(top or [("无可用节点", "31")])
    sub_box = []
    for row, top in zip(table(rows, maxw=maxw), tops):
        sub_box += [row, "  " + clip(top, maxw - 2)]

    inner = max(width(ln) for ln in line_box + sub_box)
    box("分流线", line_box, inner)
    if loc in AI_BLOCKED_LOC:
        warn(f"AI 线从 {loc} 出口，Claude / OpenAI 会拒绝 → `infra net tune AI`")
    if broken:
        warn(f"{'、'.join(broken)} 不通 → `infra net fix`（更新订阅并重新调出口）")
    if gw_down:
        warn(f"{'、'.join(gw_down)} 登录失败；ssh-direct 不经过 Clash，调出口修不了")
    box("订阅", sub_box, inner)


def sub_info(p):
    """订阅的 [流量, 到期, 更新时间] 三个单元格，快用完 / 快到期 / 久未更新时变色。"""
    info = p.get("subscriptionInfo") or {}
    total, used = info.get("Total", 0), info.get("Upload", 0) + info.get("Download", 0)
    if total:
        r = used / total
        quota = c("31" if r > 0.95 else "33" if r > 0.8 else None, f"{used / 2**30:.0f}/{total / 2**30:.0f} GB")
    else:
        quota = c("2", "流量未知")
    exp = info.get("Expire")
    if exp:
        days = (exp - time.time()) / 86400
        expire = c("31" if days < 3 else "33" if days < 7 else None,
                   "到期 " + time.strftime("%Y-%m-%d", time.localtime(exp)))
    else:
        expire = c("2", "不限期")
    try:
        age = (datetime.date.today() - datetime.date.fromisoformat((p.get("updatedAt") or "")[:10])).days
        updated = c("2" if age < 2 else "33", {0: "今天更新", 1: "昨天更新"}.get(age, f"{age} 天前更新"))
    except ValueError:
        updated = c("2", "未更新")
    return [quota, expire, updated]


def retest_groups(api, proxies):
    """测自动组而不是 select 组：mihomo 测完会按新结果重选，出口跟着刷新。
    顺序有讲究：先并行测各订阅的节点（互不重叠），再测 AI 的各档（前者的子集，错开以免挤占），
    最后测两个 fallback——它们的成员是上面的组，要等成员选好了，测出来的存活才是真的。
    AI 的测速给 5 秒：经中转握手到 Anthropic 常要 2 秒多，3 秒会把能用的节点误判成挂了。"""
    progress(True, "测速")
    tiers = (proxies.get("AI 自动") or {}).get("all") or []
    with cf.ThreadPoolExecutor() as ex:
        list(ex.map(api.group_delay, [f"{n} 自动" for n in subs(proxies)]))
    for g in tiers:
        api.group_delay(g, AI_TEST, AI_EXPECT, AI_TIMEOUT)
    api.group_delay("自动容灾")
    api.group_delay("AI 自动", AI_TEST, AI_EXPECT, AI_TIMEOUT)
    progress(False)


def ssh_config(host):
    """`ssh -G` 的结果 {键: 值}；~/.ssh/config 里没有这个别名时返回 None（ssh -G 会原样回显主机名）。"""
    try:
        out = subprocess.run(
            [SSH, "-G", host], capture_output=True, text=True, timeout=5
        ).stdout
    except (OSError, subprocess.TimeoutExpired):
        return None
    cfg = dict(ln.split(" ", 1) for ln in out.splitlines() if " " in ln)
    if cfg.get("hostname", host).lower() == host.lower():
        return None
    return cfg


def ssh_login(host):
    """按 ~/.ssh/config 实际会走的路径登录一次，返回毫秒；失败返回 None。"""
    t = time.time()
    try:
        ok = subprocess.run(
            [SSH, "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host, "true"],
            capture_output=True,
            timeout=15,
        ).returncode == 0
    except subprocess.TimeoutExpired:
        ok = False
    return int((time.time() - t) * 1000) if ok else None


def probe_ssh(host):
    """(是否登录成功——未配置时为 None, 走哪条路, 登录毫秒)"""
    cfg = ssh_config(host)
    if cfg is None:
        return None, "", None
    via = "ssh-direct" if "ssh-direct" in cfg.get("proxycommand", "") else "经 Clash"
    ms = ssh_login(host)
    return bool(ms), via, ms


def fzf(lines, prompt):
    if not shutil.which("fzf"):
        die("需要 fzf")
    r = subprocess.run(
        ["fzf", "--ansi", "--prompt", prompt, "--height", "~60%", "--reverse",
         "--delimiter", "\t", "--with-nth", "2..", "--no-sort"],
        input="\n".join(lines), capture_output=True, text=True,
    )
    if r.returncode != 0:
        sys.exit(0)
    return r.stdout.strip().split("\t", 1)[0]


def cmd_pick(api, group=None):
    proxies = api.proxies()
    selectable = [n for n in LINES + subs(proxies) if proxies.get(n, {}).get("type") == "Selector"]
    if group is None:
        rows = [[c("1", g), hops(chain(proxies, g)[1:])] for g in selectable]
        lines = [f"{g}\t{row}" for g, row in zip(selectable, table(rows, flex=1, maxw=term_width() - 6))]
        group = fzf(lines, "分组 › ")
    if group not in proxies:
        die(f"没有分组 {group}；可选：{', '.join(selectable)}")

    progress(True)
    api.group_delay(group)
    progress(False)
    proxies = api.proxies()
    g = proxies[group]
    rows = []
    for name in g["all"]:
        p = proxies.get(name, {})
        is_group = p.get("type") in ("Selector", "URLTest", "Fallback")
        mark = c("32", "●") if name == g["now"] else c("2", "○")
        dl = "" if name == "DIRECT" else fmt_delay(last_delay(p))
        rows.append([mark, dl, short(name), hops(chain(proxies, name)[1:]) if is_group else ""])
    lines = [f"{name}\t{row}" for name, row in zip(g["all"], table(rows, right={1}, flex=3, maxw=term_width() - 6))]
    choice = fzf(lines, f"{group} › ")
    api.select(group, choice)
    print(f" {OK} {c('1', group)} → {choice}")


# ---------------------------------------------------------------- tune / update / fix
#
# 打分统一是（失败次数, 成功耗时的中位数），越小越好。


def score(times, rounds):
    ok = sorted(t for t in times if t)
    return rounds - len(ok), ok[len(ok) // 2] if ok else float("inf")


def fmt_score(s, rounds, slow):
    fails, med = s
    if fails >= rounds:
        return c("31", "全部失败")
    return fmt_delay(med, slow, slow * 2) + (c("31", f" 失败 {fails}") if fails else "")


def clearly_better(a, b, min_gain):
    """a 比 b 明显好：失败更少，或同样失败次数下快 20% 以上且至少快 min_gain 毫秒。
    差不多时不换，免得掐断走在当前出口上的长连接。"""
    if a[0] != b[0]:
        return a[0] < b[0]
    return b[1] - a[1] >= max(min_gain, 0.2 * b[1])


def tune_box(api, line, what, cands, orig, cells):
    """一条分流线的实测结果：每个候选一行（● 是当前出口），cells[cand] 是它的成绩单元格。"""
    proxies = api.proxies()
    rows = [
        [f"{c('32', '●') if cand == orig else c('2', '○')} {cand}", cells[cand], hops(chain(proxies, cand)[1:])]
        for cand in cands
    ]
    box(f"{line} · {what}", table(rows, flex=2, maxw=term_width() - 4))


def report(line, target, orig):
    """打印调整结果，返回出口是否变了。"""
    if target == orig:
        print(c("2", f"   ✓ 保持 {orig}"))
    else:
        print(f"   {c('33', '→')} {c('1', line)} 改为 {c('1', target)}" + c("2", f"（原来是 {orig}）"))
    return target != orig


def tune_http(api, line, rounds=3):
    """候选都是 mihomo 的组或 DIRECT，直接对候选测延迟，不用切换分组。
    默认候选（排第一的自动组 / DIRECT）稳定可用就用它：自动组自己会在节点间容灾，
    钉在某个订阅上反而没了容灾。它不可用时才钉到实测最好的候选。
    BY_SPEED 里的线默认候选「通」还不够：别的候选明显快过它就用别的，否则用它。"""
    url, expected = HTTP_LINES[line]
    g = api.proxies()[line]
    cands, orig = g["all"], g["now"]
    timeout = AI_TIMEOUT if line == "AI" else 5000

    def measure(cand):
        return score([api.delay(cand, url, expected, timeout) for _ in range(rounds)], rounds)

    progress(True, f"实测 {line}")
    with cf.ThreadPoolExecutor() as ex:
        scores = dict(zip(cands, ex.map(measure, cands)))
    progress(False)
    host = re.sub(r"^(www|api)\.", "", url.split("/")[2])
    tune_box(api, line, f"{host} ×{rounds}", cands, orig,
             {k: fmt_score(v, rounds, 500) for k, v in scores.items()})
    default = cands[0]
    allowed = [x for x in cands if x == orig or x in TUNE_ONLY.get(line, cands)]
    best = min(allowed, key=scores.get)
    if scores[best][0] >= rounds:
        hint = "；可以用 `infra net pick` 手动选" if line in TUNE_ONLY else ""
        print(c("31", f"   ✗ 能自动选的候选（{'、'.join(allowed)}）都不通，保持 {orig}{hint}"))
        return False
    pinned = line not in BY_SPEED and scores[default][0] != 0
    if line in BY_SPEED:  # 和默认的差不多就回到默认：直连不耗代理流量
        target = best if clearly_better(scores[best], scores[default], 50) else default
    elif not pinned:
        target = default
    else:  # 差不多时不动，免得掐断走在当前出口上的长连接
        target = best if clearly_better(scores[best], scores[orig], 50) else orig
    api.select(line, target)
    changed = report(line, target, orig)
    if pinned and target != default:
        warn(f"默认出口 {default} 不可用，暂时钉在 {target}；恢复后再执行一次 `infra net tune {line}`")
    return changed


def cmd_tune(api, lines=None):
    proxies = api.proxies()
    lines = lines or LINES
    for line in lines:
        if line not in LINES:
            die(f"没有分流线 {line}；可选：{', '.join(LINES)}")
        if line not in proxies:
            die(f"没有分组 {line}，先执行 `infra net setup`")
    retest_groups(api, proxies)  # 先让各自动组按最新测速重选，再比较候选
    changed = False
    for line in [x for x in HTTP_LINES if x in lines]:  # 按 HTTP_LINES 的顺序，见那里的注释
        changed |= tune_http(api, line)
    if changed:
        print(c("2", " 已建立的连接（如 Rex 隧道）仍走旧出口，断开重连后才换。"))


def update_provider(api, name):
    """更新一份订阅；成功返回 None，失败返回 mihomo 给的原因。"""
    try:
        api.call("PUT", f"/providers/proxies/{provider_key(name)}", timeout=60)
        return None
    except urllib.error.HTTPError as e:
        try:
            return json.loads(e.read()).get("message") or f"HTTP {e.code}"
        except ValueError:
            return f"HTTP {e.code}"


def cmd_update(api):
    """mihomo 拉订阅走「订阅更新」组（默认直连）。直连失败的订阅，依次把这个组切到各订阅的
    自动组再重试——借别家机场的节点去拉，自家的节点放在最后（它可能正是坏掉的那份）。
    结束时切回原来的路线，日常的定时更新仍然直连。"""
    proxies = api.proxies()
    names = subs(proxies)
    if not names:
        die("当前内核没有仓库的订阅分组：执行 `infra net setup`，在 Clash Verge 选中汇总订阅；"
            "若仍无分组，检查全局扩展脚本是否加载失败。")
    w = max(width(n) for n in names)
    route = proxies.get(ROUTE)
    if route is None:  # 旧脚本没有这个组：只能按 mihomo 默认的路线拉一次
        warn(f"当前配置没有「{ROUTE}」组，失败时无法换路线重试；执行 `infra net setup` 更新分流脚本。")
    routes = route["all"] if route else [None]
    orig = route["now"] if route else None
    pending, errors = list(names), {}
    try:
        for r in routes:
            if not pending:
                break
            if r is not None:
                if r != "DIRECT" and not any(api.group_delay(r).values()):
                    continue  # 这条路线本身没有可用节点
                api.select(ROUTE, r)
            via = {"DIRECT": "直连", None: "按规则"}.get(r, f"经 {r}")
            progress(True, f"{via}拉取订阅")
            with cf.ThreadPoolExecutor() as ex:
                res = dict(zip(pending, ex.map(lambda n: update_provider(api, n), pending)))
            progress(False)
            for n in list(pending):
                if res[n] is None:
                    print(f" {OK} {pad(c('1', n), w)}  {c('2', via)}")
                    pending.remove(n)
                else:
                    errors[n] = f"{via}：{res[n]}"
                    if r is not None and r != routes[-1]:
                        print(c("2", f" · {pad(n, w)}  {via}失败（{res[n]}），换路线重试"))
    finally:
        if route is not None:
            api.select(ROUTE, orig)
    for n in pending:
        print(f" {BAD} {pad(c('1', n), w)}  {c('31', errors[n])}")
    return not pending


def cmd_fix(api):
    print(c("1", "更新订阅"))
    cmd_update(api)
    print()
    print(c("1", "调整出口"))
    cmd_tune(api)
    print()
    cmd_status(api, retest=False)


def main():
    args = sys.argv[1:]
    api = Api()
    if args[:1] == ["status"]:
        return cmd_status(api, retest="-n" not in args)
    if args[:1] == ["pick"]:
        return cmd_pick(api, args[1] if len(args) > 1 else None)
    if args[:1] == ["tune"]:
        return cmd_tune(api, args[1:])
    if args[:1] == ["update"]:
        return cmd_update(api) or sys.exit(1)
    if args[:1] == ["fix"]:
        return cmd_fix(api)
    die("用法见 infra net --help")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
