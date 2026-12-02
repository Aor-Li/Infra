"""clash-converge：把 Clash Verge 收敛到仓库的配置——导入清单里缺的订阅、分流脚本、外部控制器。

    clash-converge           应用；有差异且 Verge 在运行时会重启它（断网几秒）
    clash-converge --check   只列出待应用的变更，不做任何改动（switch 时由 activation 执行）
    clash-converge --state   给 trait/cli/net 用：JSON {hint, summary}，不做任何改动

不在 PATH 上。人的入口是 `infra net setup`（trait/cli/net 转调本程序）；本程序经
aor.control.clash.converge 公开。

switch 不会改动代理：网络只在你执行 `infra net setup` 时才会变。不一致时 switch 与
`infra net status` 都会提示。

订阅有哪些、什么顺序由 sops 下发的订阅清单决定（见 load_subs），不看 Verge 里导入了什么。
"""

import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import yaml

VERGE = "@verge@"  # Clash Verge 的配置目录
TEMPLATE = "@template@"
SUBSCRIPTIONS = "@subscriptions@"  # sops 解密后的订阅清单
TTY = sys.stdout.isatty()


def c(code, s):
    return f"\033[{code}m{s}\033[0m" if TTY and code else s


def die(msg):
    print(c("31", f"clash-converge: {msg}"), file=sys.stderr)
    sys.exit(1)


def provider_key(group):
    """订阅分组名 → provider 名（mihomo 里两者不能重名，见 clash-script.js）。"""
    return group.lower()


def load_subs(wait_s=0):
    """订阅清单：entity/users/aor/secrets.yaml 的 clash.subscriptions，经 sops 解密到本机。

    内容是 YAML 列表 [{name, url, summary?, ai?}]，顺序即「自动容灾」的优先级；恰好一项
    summary: true，它是全局脚本改写的汇总订阅，其余订阅激活时保留原生节点供救急。
    ai: true 的订阅单独成「AI 备用」一档（见 clash-script.js）。
    清单在所有机器上一致，所以分流结构不再取决于本机 Verge 里恰好导入了哪些订阅。"""
    if wait_s:  # 第一次 switch 时 sops-nix 的 launchd agent 与 activation 并行，等它解密
        wait(lambda: os.path.exists(SUBSCRIPTIONS), wait_s)
    text = read(SUBSCRIPTIONS)
    if text is None:
        die(f"读不到订阅清单 {SUBSCRIPTIONS}：sops 没解密？本机需要 ~/.config/sops/age/keys.txt。")
    out = []
    for s in yaml.safe_load(text) or []:
        if not s.get("name") or not s.get("url"):
            die("订阅清单的每一项都要有 name 与 url。")
        out.append({
            "name": s["name"],
            "key": provider_key(s["name"]),
            "url": s["url"],
            "summary": bool(s.get("summary")),
            "ai": bool(s.get("ai")),
        })
    if sum(s["summary"] for s in out) != 1:
        die("订阅清单里要恰好一项 summary: true（汇总订阅）。")
    return out


# Verge 的配置文件归 Verge 所有：GUI 每改一次设置就整份重写，所以不能做成只读 symlink。
# 这里只把少数几项「收敛」到期望值，其余设置照旧归 GUI。只在手动执行 `infra net setup` 时改动，
# 幂等：没有差异就什么都不做。switch 只跑 `--check`（plan_setup 不带副作用）。
#
# Verge 运行时把配置握在内存里，退出时还会写回磁盘，所以有差异时顺序必须是
# 先退出 Verge → 再写文件 → 再启动，否则改动会被它覆盖掉。

# 控制器 secret 不归这里管，用 Verge 当时的值（每次从 clash-verge.yaml 读）：
#   - Verge 2.5.10 自己把控制器的 CORS 限死在它的几个来源，网页碰不到 127.0.0.1:9097；
#   - 同用户的进程本来就能读 clash-verge.yaml，随机 secret 几乎不加防护；
#   - Verge 启动时会把写进去的 secret 改回 set-your-secret，跟它抢只会每次都报差异、
#     重启后用旧 secret 探测失败。
CONTROLLER = "127.0.0.1:9097"
# 生成的 Script.js 里带这些字样之一，用来判断是不是用户自己的脚本（后一个是改名前生成的）
MARKERS = ("infra net setup", "netsel setup")


def verge_remotes():
    """Verge 里导入的远程订阅。Verge 随时可能在重写 profiles.yaml，读到半截时当作空。"""
    try:
        with open(os.path.join(VERGE, "profiles.yaml")) as f:
            items = (yaml.safe_load(f) or {}).get("items") or []
    except (OSError, yaml.YAMLError):
        return []
    return [it for it in items if it.get("type") == "remote"]


def render_script(subs):
    # Verge 的全局脚本会在每份订阅上运行，按 Verge 里的订阅名区分。只在汇总订阅上启用
    # 分流；它还没导入时脚本对所有订阅都不改写，保证救急订阅始终能直接选节点。
    # 按 URL 认订阅：Verge 给订阅起的名字（如 jms-1265282.yaml）不可控。
    summary = next(s for s in subs if s["summary"])
    managed_name = next((it.get("name") for it in verge_remotes() if it.get("url") == summary["url"]), None)
    found = [{k: s[k] for k in ("name", "key", "url", "ai")} for s in subs]
    with open(TEMPLATE) as f:
        return (f.read()
                .replace("__SUBS__", json.dumps(found, ensure_ascii=False, indent=2))
                .replace("__NETSEL_PROFILE__", json.dumps(managed_name, ensure_ascii=False)))


def sync_profiles(subs):
    """清单里有、Verge 里没有的订阅，经 clash://install-config 让 Verge 自己导入——profiles.yaml
    归 Verge 所有（它会整份重写），这里不直接写。Verge 里多出来的订阅只提示、不删：可能是
    临时加的救急订阅。"""
    want = {s["url"] for s in subs}
    for it in verge_remotes():
        if it.get("url") not in want:
            print(c("33", f"Verge 里有清单之外的订阅「{it.get('name')}」，未改动；不需要的话在 GUI 里删掉。"))
    have = {it.get("url") for it in verge_remotes()}
    missing = [s for s in subs if s["url"] not in have]
    for s in missing:
        # 只能带 url 一个参数：Verge（2.5.10）把 url= 之后的全部内容当链接，再带 &name=… 会
        # 被拼进订阅链接里。订阅名由 Verge 自己取（机场下发的名字），反正这里按 URL 认订阅。
        q = urllib.parse.urlencode({"url": s["url"]})
        print(f"导入订阅 {s['name']} …", end=" ", flush=True)
        # deep link 在 Verge 未运行时会把它拉起来；PATH 的讲究同 cmd_setup 末尾的 open
        env = dict(os.environ, PATH="/usr/bin:/bin:/usr/sbin:/sbin")
        subprocess.run(["/usr/bin/open", "-g", f"clash://install-config?{q}"], env=env)
        url = s["url"]
        if wait(lambda: url in {it.get("url") for it in verge_remotes()}, 60):
            print(c("32", "ok"))
        else:
            print(c("31", "60 秒内没出现在 Verge 里，下次 `infra net setup` 再试"))


def read(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return None


def converge_yaml(path, fn):
    """fn 原地改 dict；返回新文本，没有变化时返回 None。"""
    old = read(path) or ""
    d = yaml.safe_load(old) or {}
    before = json.dumps(d, sort_keys=True, default=str)
    fn(d)
    if json.dumps(d, sort_keys=True, default=str) == before:
        return None
    return "# Generated by Clash Verge\n\n" + yaml.safe_dump(
        d, allow_unicode=True, sort_keys=False
    )


# macOS 自带工具写绝对路径：home-manager activation 的 PATH 里只有少数 nix 包。
def verge_running():
    return subprocess.run(["/usr/bin/pgrep", "-xq", "clash-verge"]).returncode == 0


def quit_verge():
    """优先走 AppleEvent 正常退出；在没有 GUI 会话、或调用方没有「自动化」授权（activation
    里常见）时退回 SIGTERM。后者不会把内存里的配置写回，对这里反而无害。"""
    try:
        r = subprocess.run(
            ["/usr/bin/osascript", "-e", 'quit app "Clash Verge"'], capture_output=True, timeout=10
        )
        if r.returncode == 0 and wait(lambda: not verge_running(), 10):
            return
    except subprocess.TimeoutExpired:
        pass
    subprocess.run(["/usr/bin/pkill", "-TERM", "-x", "clash-verge"])


def wait(cond, timeout):
    end = time.time() + timeout
    while time.time() < end:
        if cond():
            return True
        time.sleep(0.5)
    return False


def plan_setup(subs):
    """算出要让 Verge 收敛到清单还差什么，不做任何改动：(缺的订阅, {path: (新内容, 说明)})。"""
    have = {it.get("url") for it in verge_remotes()}
    missing = [s for s in subs if s["url"] not in have]

    writes = {}
    script_path = os.path.join(VERGE, "profiles", "Script.js")
    js = render_script(subs)
    if read(script_path) != js:
        writes[script_path] = (js, "全局扩展脚本（分流：" + "、".join(s["name"] for s in subs) + "）")

    def clash(d):
        if not d.get("external-controller"):
            d["external-controller"] = CONTROLLER

    def verge(d):
        d["enable_external_controller"] = True
        # 保留 GUI 的自定义绕过项；Tailscale 由系统 VPN 直接承载，不进 HTTP 代理。
        bypass = [s.strip() for s in re.split(r"[;,]", d.get("system_proxy_bypass") or "") if s.strip()]
        for entry in ("100.64.0.0/10", "fd7a:115c:a1e0::/48", "*.ts.net"):
            if entry not in bypass:
                bypass.append(entry)
        d["system_proxy_bypass"] = ",".join(bypass)  # macOS 使用逗号分隔

    for name, fn, what in [
        ("clash-verge.yaml", clash, "外部控制器地址"),
        ("verge.yaml", verge, "外部控制器与 Tailscale 系统代理绕过"),
    ]:
        new = converge_yaml(os.path.join(VERGE, name), fn)
        if new is not None:
            writes[os.path.join(VERGE, name)] = (new, what)
    return missing, writes


def pending(subs):
    """待应用的变更，一项一句；为空表示 Verge 已与清单一致。"""
    missing, writes = plan_setup(subs)
    out = ["缺订阅 " + "、".join(s["name"] for s in missing)] if missing else []
    return out + [what for _, what in writes.values()]


def drift_hint():
    """`infra net status` 总览顶部的一行提示：清单与 Verge 不一致时提醒执行 setup，一致时为 None。"""
    if not os.path.isdir(VERGE):
        return None
    if not os.path.exists(SUBSCRIPTIONS):
        return f"订阅清单 {SUBSCRIPTIONS} 还没解密（本机有 ~/.config/sops/age/keys.txt 吗？）"
    todo = pending(load_subs())
    return "待应用：" + "；".join(todo) + "。执行 `infra net setup`" if todo else None


def cmd_check():
    """switch 时由 activation 调用：只报告，不导入、不写文件、不重启 Verge。"""
    if not os.path.isdir(VERGE):
        print("Clash Verge：还没有 配置目录（尚未首次启动），跳过检查。")
        return
    todo = pending(load_subs(wait_s=15))
    if not todo:
        print("Clash Verge：已与订阅清单一致。")
        return
    print(c("33", "Clash Verge 有待应用的变更，执行 `infra net setup` 应用（会重启 Verge，网络断几秒）："))
    for t in todo:
        print(c("33", f"  - {t}"))


def cmd_setup():
    if not os.path.isdir(VERGE):
        print("还没有 Clash Verge 配置目录（尚未首次启动），先打开一次 Clash Verge。")
        return

    subs = load_subs()
    # 先导入：生成脚本要用汇总订阅在 Verge 里的名字
    sync_profiles(subs)
    missing, writes = plan_setup(subs)
    script_path = os.path.join(VERGE, "profiles", "Script.js")

    if not writes:
        print("Clash Verge：分流脚本与控制器配置已是最新。")
        return

    was_running = verge_running()
    if was_running:
        print("退出 Clash Verge …（网络会中断几秒）")
        quit_verge()
        if not wait(lambda: not verge_running(), 15):
            die("Clash Verge 没能退出，未做任何修改。")

    for path, (text, what) in writes.items():
        if path == script_path:
            old = read(path)
            if old is not None and not any(m in old for m in MARKERS):
                shutil.copy2(path, path + ".bak")  # 只备份用户自己写的脚本，不备份上一次生成的
        with open(path, "w") as f:
            f.write(text)
        if path == script_path or path.endswith("clash-verge.yaml"):
            os.chmod(path, 0o600)  # 订阅 token / 控制器 secret
        print(f"已更新：{what}")

    if was_running:
        # open 拉起的 App 继承调用方环境；PATH 里没有 /usr/sbin 时 Verge 的 set_dns.sh 会因找不到
        # scutil 而没接管系统 DNS——TUN 下只剩裸 IP 连接，按域名的分流全部落空。
        env = dict(os.environ, PATH="/usr/bin:/bin:/usr/sbin:/sbin")
        subprocess.run(["/usr/bin/open", "-g", "-a", "Clash Verge"], env=env)
        if wait(probe, 30):
            print("Clash Verge 已重启，新配置生效。")
        else:
            print(c("33", "Clash Verge 已启动，但 30 秒内没连上控制器；稍后用 `infra net status -n` 检查。"))
    else:
        print("Clash Verge 未运行，下次启动时生效。")


def probe():
    """控制器是否已经应答。每次重读 clash-verge.yaml：Verge 启动时可能改写它（含 secret）。"""
    try:
        conf = yaml.safe_load(read(os.path.join(VERGE, "clash-verge.yaml")) or "") or {}
    except yaml.YAMLError:
        return False
    ctl = conf.get("external-controller") or CONTROLLER
    if ctl.startswith(":"):
        ctl = "127.0.0.1" + ctl
    # 控制器在本机，别让环境里的 http_proxy 把请求绕回 Clash
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(
        f"http://{ctl.replace('0.0.0.0', '127.0.0.1')}/version",
        headers={"Authorization": f"Bearer {conf.get('secret') or ''}"},
    )
    try:
        with opener.open(req, timeout=2) as r:
            return r.status == 200
    except (OSError, urllib.error.URLError):
        return False


def cmd_state():
    summary = None
    if os.path.exists(SUBSCRIPTIONS):
        summary = next((s["name"] for s in load_subs() if s["summary"]), None)
    json.dump({"hint": drift_hint(), "summary": summary}, sys.stdout, ensure_ascii=False)


def main():
    args = sys.argv[1:]
    if args == ["--check"]:
        return cmd_check()
    if args == ["--state"]:
        return cmd_state()
    if args:
        die("用法：clash-converge [--check | --state]")
    cmd_setup()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
