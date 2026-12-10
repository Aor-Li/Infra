# 关掉它你会失去：`infra agent`——受管 Run 的命令行入口。
#
# 可用条件：本机有受管 Run 的控制接口（aor.control.automation）。这里只有转调：各动作的实现在
# trait/ai/automation 的 agentctl 里，术语与规则见 trait/ai/automation/automation.nix。
#
# 动作按调用者分三组。调用者由程序在启动 Run 时写进环境的 Run 编号判断；这是防误操作，不是安全边界。
#   用户            run  resume  list  show  attach  stop  unlock
#   Main Run        begin  finish  spawn  wait  send  close      （用户本人也可调用 wait、send、close）
#   Delegated Run   report
# 尚未实现：attach；resume 目前只能接回 Main Run。
#
# 待实现：开发环境。agentctl 已经接受放在动作名之前的 `--env-activate <激活程序>`（约定见
# trait/ai/automation/agentctl/launch.py 的 activation），这里还没有传：Env 一侧的激活程序尚未提供。
# 目前一律不激活，Job 和 Run 的记录里注明「未激活：本机没有 Env」。
{
  den.aspects.cli.agent.homeManager =
    { config, ... }:
    let
      automation = config.aor.control.automation or null;
      action = name: about: {
        inherit name about;
        run = [
          automation.program
          name
        ];
      };
    in
    {
      aor.cli.domains.agent = {
        about = "agent 协作：让多个 AI agent 按角色分工，过程可管理、可追溯";
      }
      // (
        if automation == null then
          { unavailable = "未启用 ai.automation"; }
        else
          {
            actions = [
              (action "run" "在当前终端启动一个 agent 会话；--role 指定角色，--bare 不带角色")
              (action "resume" "把中断的会话接回来")
              (action "list" "列出会话")
              (action "show" "查看一个会话或其中某个 agent 的记录")
              (action "stop" "结束一个会话；--force 同时终止还在运行的子 agent")
              (action "unlock" "强制解除当前项目目录的占用和任务锁（只限用户本人）")
              (action "begin" "开始一项任务（/infra:<名字> 流程的第一步）")
              (action "finish" "结束当前任务；--abandon 表示放弃")
              (action "spawn" "委派一个子 agent 去做一部分工作")
              (action "wait" "等待子 agent 的状态变化")
              (action "send" "给回报过的子 agent 发新的指令或答复")
              (action "close" "关闭子 agent 的终端面板")
              (action "report" "子 agent 回报这一轮的结果，正文从标准输入读取")
            ];
          }
      );
    };
}
