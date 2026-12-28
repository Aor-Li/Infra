# 提供：`infra agent`——受管 Run 的命令行入口。
#
# 可用条件：本机有受管 Run 的控制接口（aor.control.automation）。这里只有转调：各动作的实现在
# trait/ai/automation 的 agentctl 里，术语与规则见 trait/ai/automation/automation.nix。
#
# 动作按调用者分三组。调用者由程序在启动 Run 时写进环境的 Run 编号判断；这是防误操作，不是安全边界。
#   用户            run  resume  list  show  attach  stop  reset  unlock  accounts  login    （accounts 谁都可以调用）
#   Main Run        pause  unpause  spawn  wait  send  close    （用户本人也可调用 pause、unpause、wait、send、close）
#   Delegated Run   report；有委派权的还可 spawn，wait / send / close 只操作直接子 Run
#
# run 和 resume 标了 stay：`infra` 进程留在原地当 harness 的父进程。Rex server 重启后靠
# `infra agent resume <编号>` 把 Run 接回来，而它只信任「上报者就是这条命令启动的程序」的记录——
# `infra` 要是把自己 exec 成 agentctl 再 exec 成 harness，上报的进程就不再是 `infra`
# （实测与约定见 trait/ai/automation/agentctl/restore.py）。
#
# 开发环境：本机有 Env 的控制接口（aor.control.env）时，把它的激活程序放在动作名之前传给 agentctl
# （`--env-activate`，约定见 trait/ai/automation/agentctl/launch.py 的 activation）。agentctl 不认识 Env，
# Env 也不认识受管 Run，两边在这里接上。本机没有 Env 时不传，Job 和 Run 的记录里注明「未激活：本机没有 Env」。
{
  den.aspects.cli.agent.homeManager =
    { config, lib, ... }:
    let
      automation = config.aor.control.automation or null;
      env = config.aor.control.env or null;
      action = name: about: {
        inherit name about;
        run = [
          automation.program
        ]
        ++ lib.optionals (env != null) [
          "--env-activate"
          env.activate
        ]
        ++ [ name ];
      };
      staying = name: about: action name about // { stay = true; };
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
              (
                (staying "run" "启动受管 Role；--bare --account <账号> 直接运行 harness，可接 -- resume 等原生参数")
                // {
                  execOnFlag = "--bare";
                }
              )
              (staying "resume" "把中断的会话或子 agent 接回来（终端重启后会自动执行）")
              (action "accounts" "列出可用的 agent 程序和具名账号")
              (action "login" "登录一个具名账号（共享账号目录的节点只需一次）；远程登录时加 -- --device-auth")
              (action "list" "列出会话")
              (action "show" "查看一个会话或其中某个 agent 的记录")
              (action "attach" "把焦点切到某个 agent 所在的终端面板")
              (action "stop" "结束一个会话；--force 同时终止还在运行的子 agent")
              (action "reset" "预览并重置当前 Root 的一整代 Job，保留任务材料")
              (action "unlock" "强制解除当前 Root 的占用登记（只限用户本人）")
              (action "pause" "暂停 Job 并释放写 Job 名额")
              (action "unpause" "继续暂停的 Job 并核对各仓 HEAD")
              (action "spawn" "委派一个子 agent 去做一部分工作；--account 指定账号，--harness 指定 agent 程序")
              (action "wait" "等待子 agent 的状态变化")
              (action "send" "给回报过的子 agent 发新的指令或答复")
              (action "close" "关闭子 agent 的终端面板")
              (action "report" "子 agent 回报这一轮的结果，正文从标准输入读取")
            ];
          }
      );
    };
}
