"""一次调用的环境：谁在调用、在哪台主机、状态目录和 harness 表在哪。"""
import json
import os
import socket
from pathlib import Path


class Refused(Exception):
    """动作被拒绝。消息直接给调用者看，要说明原因和下一步。"""


class Context:
    def __init__(self, environ=None, cwd=None, activate=None):
        env = self.environ = dict(os.environ if environ is None else environ)
        self.cwd = Path(cwd or os.getcwd()).resolve()
        self.host = env.get("INFRA_AGENT_HOST") or socket.gethostname()
        # 正式安装时由 agentctl 的包装脚本给出（automation.nix 的 aor.agent.stateDir）；这里的缺省值与它一致。
        self.state = Path(env.get("INFRA_AGENT_STATE") or Path.home() / ".infra/agent")
        self.host_state = self.state / "host" / self.host
        shared = env.get("INFRA_AGENT_SHARED_ACCOUNTS")
        self.account_root = Path(shared) if shared else self.host_state / "accounts"
        # 集群的 HOME 在节点本地，即使 ~/.infra 软链到共享盘，这里的数据库仍在本机。
        data_home = Path(env.get("XDG_STATE_HOME") or Path(env.get("HOME") or Path.home()) / ".local/state")
        self.account_local = data_home / "infra/account-state" / self.host
        # 调用者：程序在启动 Run 时写进环境的编号。没有就是用户本人。
        self.run = env.get("INFRA_AGENT_RUN")
        self.job = env.get("INFRA_AGENT_JOB")
        self.root = env.get("INFRA_AGENT_ROOT")
        self.in_rex = bool(env.get("REX_BLOCK"))
        # 激活开发环境的程序，由调用者作为参数传入；None 表示本机没有 Env。约定见 launch.activation。
        self.activate = activate

    @property
    def catalog(self):
        path = self.environ.get("INFRA_AGENT_CATALOG")
        if not path:
            raise Refused("没有 harness 表：INFRA_AGENT_CATALOG 未设置")
        return json.loads(Path(path).read_text())

    @property
    def is_user(self):
        return self.run is None

    @property
    def is_main(self):
        return self.run == "r1"

    @property
    def is_delegated(self):
        return self.run is not None and self.run != "r1"
