# 提供：所有 AI 能力——agent 程序本体、账号切换、Role，以及按 Role 启动和委派 agent 的受管 Run。
#
# 问：AI 能力的哪一部分？
#   harness/  agent 程序本体，一个 harness 一个叶子
#   instructions/  集群共享的全局指令，由实体显式 include
#   account/  订阅账号：日常默认登录的切换，以及受管 Run 点名使用的具名账号
#   role/     与 harness 无关的职责定义，一个 Role 一个叶子
#   automation/  受管 Run：agentctl 程序与运行协议，术语与规则见 automation/automation.nix
#   skill/    skill 来源的统一管理，一个来源一个叶子；各 harness 装的是同一份
#   mcp/      MCP server 的统一声明，一个 server 一个叶子；这里只带上那张表，叶子由 entity 显式 include（见 mcp/mcp.nix）
#
# prompt、插件等其余资产仍由各 harness 按自己默认的方式管理（如 Claude 的插件市场）。
# Infra 只写它声明拥有的文件，不接管 harness 的整个配置目录——共享目录会让各家的私有写入与扫描规则
# 互相干扰；Role 也因此经启动参数叠加，不写进配置目录。
#
# TODO: 定一条所有开发与评审 agent 共用的注释规范，并定它放在哪、怎么送到各 agent（Role 的说明、skill
#   还是全局指令）：注释只写当前的设计和它的道理，不写被否掉的方案、定下策略的日期和测试记录。它不限于
#   本仓；本仓 AGENTS.md §0 现在还要求把否掉的方案写进实现文件，定下来后一起改，已有的注释照新规范清理。
{ den, ... }:
{
  flake-file.inputs.llm-agents.url = "github:numtide/llm-agents.nix";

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
        den.aspects.ai.role
        den.aspects.ai.skill
        den.aspects.ai.mcp
        den.aspects.ai.automation
      ];
    };
}
