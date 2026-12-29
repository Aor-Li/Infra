# 提供：所有 agent 程序本体与各自的私有配置。
#
# Harness：agent 程序本体（claude、codex 等）。一个 harness 一个叶子。
# 「Agent」一词留给「一个 Role 跑在一个 Harness 上的结果」，不用来指程序。
#
# 从要检查的工作目录执行 python3 <本目录>/inspect-context.py codex（或 claude）可复查日常入口。
# Codex 输出 prompt-input 里的 skill 来源与工具名；Claude 用 SDK initialize 取得命令与 agent 名，
# 因此不消耗模型回合。两者的插件缓存清单只说明文件存在，启用状态另看插件设置，hook 执行还取决于事件与信任。
# 直接启动也会发现 Home Manager 以外的内容：本机 ~/.agents、用户设置、项目指令、账号同步内容。
# 集群全局指令和 Codex 命令规则由 ../instructions/ 提供。
#
# 启动说明（aor.agent.launch.<harness>）：harness 把每个 Role 渲染成的启动方式，是它对受管 Run 的全部
# 承诺。trait/ai/automation 把各 harness 的启动说明汇总成一张表，agentctl 只查表，不认识任何 harness。
#   session.new / session.resume  新建与恢复会话的参数，{session} 是程序预定的会话编号
#   commandPrefix                 可选，选定账号和可执行文件后，用此前缀准备进程环境
#   bare.argv                     不带 Role 的启动命令
#   roles.<Role>.commandPrefix    该 Role 在目标账号环境执行的前缀，优先于 harness 的 commandPrefix
#   roles.<Role>.argv             带 Role 的启动命令，{prompt} 是初始输入的位置
#   roles.<Role>.cwd              workdir：在 Workdir 启动；run_dir：在 Run 目录启动（只读 Role）
#   roles.<Role>.access / delegates  原样来自 Role 的定义
#   session.reported              true：harness 不能在启动时指定会话编号，new 里没有 {session}；编号由它的
#                                 hook 在会话建立后回报（见下面的 aor.agent.sessionReport）
#   nested_delegation             该 harness 的 Delegated Run 能否继续委派，缺省为否。
#   attention_grace               「停下来等用户」的标记持续多少秒才算数，缺省 0。harness 的 hook 在请求批准的
#                                 那一刻就触发、随后可能被自动审查放行时用
#   account                       这个 harness 怎样按进程换账号，账号的定义见 ../account/account.nix：
#     secretEnv                     存放长期凭据的环境变量名；有它才能定义「密钥」形态的账号
#     home.env / base / share / proof  「登录」形态：配置目录由哪个环境变量指定、默认配置目录在哪、其中哪些
#                                   条目与账号无关可以共用、哪个文件存在就算登录过
#     login                         登录命令
#
# 反方向，harness 要替受管 Run 做一件事：在 Run 停下来等用户时调用 aor.agent.attention（由
# trait/ai/automation 提供，null 表示本机没有受管 Run）。约定：
#   <程序> permission   停在权限确认框上
#   <程序> failure      因 API 错误停下（额度耗尽等）
#   <程序> clear        又动起来了（用户回答了、工具执行完了、收到了新的输入）
# 程序自己判断是不是 Delegated Run，不是就什么都不做；各 harness 用自己的 hook 机制接上。
# session.reported 的 harness 还要在会话建立时调用 aor.agent.sessionReport：`<程序> <会话编号>`。
{ den, ... }:
{
  den.aspects.ai.harness.homeManager =
    { config, lib, ... }:
    {
      options.aor.agent.stateDir = lib.mkOption {
        default = "${config.home.homeDirectory}/.infra/agent";
        description = "受管 Run 的用户级状态目录，可由多台主机共享。进程登记、账号目录、GC root 与 harness 的 hook 入口按主机存在 host/<主机名>/。Infra 自己的用户级数据都放在 ~/.infra/<领域>/ 下。";
        type = lib.types.str;
      };
      options.aor.agent.launch = lib.mkOption {
        default = { };
        description = "各 harness 的启动说明，按 harness 名字索引；格式见 trait/ai/harness/harness.nix。";
        type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
      };
      options.aor.agent.attention = lib.mkOption {
        default = null;
        description = "Run 停下来等用户时由 harness 的 hook 调用的程序；约定见 trait/ai/harness/harness.nix。";
        type = lib.types.nullOr lib.types.str;
      };
      options.aor.agent.sessionReport = lib.mkOption {
        default = null;
        description = "harness 的 hook 用它回报受管 Run 的会话编号；约定见 trait/ai/harness/harness.nix。";
        type = lib.types.nullOr lib.types.str;
      };
      options.aor.agent.delegationProtocol = lib.mkOption {
        default = "";
        description = "有委派权的 Role 共用的向下运行协议，由 ai.automation 提供。";
        type = lib.types.lines;
      };
    };

  den.aspects.ai.harness.includes = [
    den.aspects.ai.harness.antigravity
    den.aspects.ai.harness.claude
    den.aspects.ai.harness.codex
    den.aspects.ai.harness.opencode
    den.aspects.ai.harness.pi
  ];
}
