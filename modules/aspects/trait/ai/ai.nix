# 关掉它你会失去：所有 AI 能力——agent 程序本体、账号切换，以及将来的角色定义。
#
# 问：AI 能力的哪一部分？
#   harness/  agent 程序本体，一个 harness 一个叶子
#   account/  订阅账号的保存与切换
#   role/     （尚未建立）与 harness 无关的角色定义：指令、skill、权限。
#             由各 harness 渲染成自己的格式，按进程显式选择，与工程开发环境独立。
#             原生交互不隐式注入 Role；受管 workflow/daemon 以 coordinator Role 作为总控。
#             已确认、待实现的 AgentEnv 与托管会话设计见 docs/adr/0003-managed-agent-execution.md。
#
# skill / prompt 等资产目前仍由各 harness 按自己默认的方式管理（如 Claude 的插件市场）。
# role/ 落地后，Infra 也只写它声明拥有的文件，不接管 harness 的整个配置目录——
# 共享目录会让各家的私有写入与扫描规则互相干扰。
{ den, ... }:
{
  flake-file.inputs.llm-agents.url = "github:numtide/llm-agents.nix";
  flake-file.inputs.matt-pocock-skills = {
    url = "github:mattpocock/skills";
    flake = false;
  };

  den.aspects.ai =
    let
      # llm-agents 里的 codex 是 Rust 包，没有 numtide 的缓存就得从源码编译。
      cache.nix.settings = {
        extra-substituters = [ "https://cache.numtide.com" ];
        extra-trusted-public-keys = [
          "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
        ];
      };
    in
    {
      os = cache;

      # standalone home 必须再写一次：nix/conf.nix 有意用整体覆盖的 `substituters`（见那里
      # 关于镜像优先级的注释），它会写进 ~/.config/nix/nix.conf，把这里的 numtide 顶掉。
      # 作为系统模块时 HM 不写 nix.conf（同样见 conf.nix），系统层那份就够了。
      homeManager =
        {
          lib,
          osConfig ? null,
          ...
        }:
        lib.mkIf (osConfig == null) cache;

      includes = [
        den.aspects.ai.harness
        den.aspects.ai.account
      ];
    };
}
