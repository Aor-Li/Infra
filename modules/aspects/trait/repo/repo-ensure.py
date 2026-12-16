"""补齐常驻仓：把本实体声明了但缺失的常驻仓 clone 到声明位置。

不在 PATH 上，人的入口是 `infra repo ensure`（trait/cli/repo 转调）；术语见 trait/repo/repo.nix。

对每个常驻仓依次判断：
  已在声明位置   不动工作区；声明了钥匙而该仓还没用它时，先验证钥匙能读到远端，再写进
                 该仓自己的 core.sshCommand（验证不过只提示，不改配置——否则会打断仓内现有的推送）。
  只在旧位置     打印迁移步骤，不自动搬：搬动会让按路径引用它的程序短暂悬空，要由人挑时机。
  两处都没有     clone，并把钥匙写进该仓的配置；远端地址保持标准写法。

退出码：全部就位为 0；有待迁移或失败的为 1。
"""

import json
import os
import subprocess
import sys

RESIDENTS = json.loads(r'''@residents@''')


def git(*args, cwd=None, env=None, quiet=False):
    return subprocess.run(
        ["git", *args],
        cwd=cwd,
        env=env,
        text=True,
        stdout=subprocess.PIPE if quiet else None,
        stderr=subprocess.PIPE if quiet else None,
    )


def is_repo(path):
    return os.path.exists(os.path.join(path, ".git"))


def ssh_command(key_file):
    # IdentitiesOnly：agent 里有别的 GitHub 钥匙时，不让 ssh 先拿它们去认证成另一个身份
    return f"ssh -i {key_file} -o IdentitiesOnly=yes"


def converge_key(repo):
    """让已存在的仓使用声明的钥匙。返回是否就位。"""
    key_file = repo["keyFile"]
    if key_file is None:
        return True
    want = ssh_command(key_file)
    have = git("config", "--local", "--get", "core.sshCommand", cwd=repo["path"], quiet=True).stdout.strip()
    if have == want:
        return True
    if not os.path.exists(key_file):
        print(f"  钥匙不存在：{key_file}（sops 未解密？检查 ~/.config/sops/age/keys.txt 后重新 switch）")
        return False
    env = dict(os.environ, GIT_SSH_COMMAND=want)
    probe = git("ls-remote", "--exit-code", repo["url"], "HEAD", env=env, quiet=True)
    if probe.returncode != 0:
        print("  钥匙读不到远端，未改动该仓配置（公钥登记到远端了吗？）")
        print("  " + probe.stderr.strip().replace("\n", "\n  "))
        return False
    git("config", "--local", "core.sshCommand", want, cwd=repo["path"])
    print(f"  已改用钥匙 {key_file}")
    return True


def clone(repo):
    env = dict(os.environ)
    key_file = repo["keyFile"]
    if key_file is not None:
        if not os.path.exists(key_file):
            print(f"  钥匙不存在：{key_file}（sops 未解密？检查 ~/.config/sops/age/keys.txt 后重新 switch）")
            return False
        env["GIT_SSH_COMMAND"] = ssh_command(key_file)
    os.makedirs(os.path.dirname(repo["path"]), exist_ok=True)
    if git("clone", repo["url"], repo["path"], env=env).returncode != 0:
        return False
    if key_file is not None:
        git("config", "--local", "core.sshCommand", ssh_command(key_file), cwd=repo["path"])
    return True


def ensure(repo):
    path, legacy = repo["path"], repo["legacyPath"]
    print(f"{repo['name']}  {path}")
    if is_repo(path):
        ok = converge_key(repo)
        print("  已就位" if ok else "  已就位，但钥匙未生效")
        return ok
    if os.path.exists(path) and os.listdir(path):
        print("  路径已存在但不是 git 仓，未改动")
        return False
    if legacy is not None and is_repo(legacy):
        print(f"  仍在旧位置 {legacy}，按下面的步骤迁移（不自动搬）：")
        for number, step in enumerate(repo["migration"], 1):
            print(f"    {number}. {step}")
        return False
    print("  缺失，开始 clone")
    ok = clone(repo)
    print("  已 clone" if ok else "  clone 失败")
    return ok


def main():
    # 与 git 自己的输出按时间顺序交错，而不是等缓冲区满
    sys.stdout.reconfigure(line_buffering=True)
    if len(sys.argv) > 1:
        print(__doc__.strip())
        return 0 if sys.argv[1] in ("-h", "--help") else 2
    results = [ensure(repo) for repo in RESIDENTS]
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
