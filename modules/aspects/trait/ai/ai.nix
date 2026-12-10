# 关掉它你会失去：所有 AI 能力——agent 程序本体、账号切换，以及将来的角色定义。
#
# 问：AI 能力的哪一部分？
#   harness/  agent 程序本体，一个 harness 一个叶子
#   account/  订阅账号的保存与切换
#   role/     （尚未建立）与 harness 无关的职责定义，一个 Role 一个叶子，见下面的「暂存」
#   skill/    （尚未建立）skill 来源的统一管理，一个来源一个叶子；合并 harness/claude 与
#             harness/codex 里重复的安装代码
#   automation/  （待实现，目前只有设计注释）受管 Run，术语与规则见 automation/automation.nix
#
# 暂存：Role 的设计（建 role/ 时搬到 role/role.nix；取舍见 docs/adr/0003-managed-agent-execution.md）
#   Role 渲染成 store 里的只读产物，启动时经 harness 的启动参数叠加到用户日常的配置目录上，不为 Role 建
#   独立配置目录（Claude：--settings、--agent、--append-system-prompt-file、--plugin-dir；Codex：
#   --profile、-c）。原生 claude / codex 不注入 Role。
#   字段：about、instructions（短）、skills（点名，不负责安装）、access（read | write）、
#   delegates（可委派给哪些 Role，默认空）、subagents（是否禁用内置子 agent）、approval（auto | ask）。
#   账号和模型不是 Role 的字段，是启动参数：同一个 Role 换账号不应该变成另一个 Role。
#   首批：orchestrator（write；delegates implementer、reviewer；可以自己动手）、implementer（write）、
#   reviewer（read）。
#   各 harness 的 .nix 在构建时把每个 Role 渲染成一份启动说明，连同账号汇总成 store 里的 catalog.json，
#   agentctl 只查这张表。
#
# 暂存：账号的设计（实现时搬到 account/account.nix）
#   账号是 account/ 下的具名对象：所属 harness、sops 凭据引用、可选的启动器；按进程注入，不依赖 caam。
#   容器账号 cc-claude 建模为带启动器的 Claude 账号。限制：环境变量不进容器、`infra` 不在 PATH（用 store
#   绝对路径）、容器里没有 nix daemon 所以不激活开发环境、只在部署了容器的机器可用。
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
