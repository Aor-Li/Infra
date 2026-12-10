# 关掉它你会失去：`infra agent`——受管 Run 的命令行入口。
#
# 可用条件：本机有受管 Run 的控制接口（aor.control.automation）。这里只有转调：各动作的实现在
# trait/ai/automation 的 agentctl 里，术语与规则见 trait/ai/automation/automation.nix。
#
# 动作按调用者分三组。调用者由程序在启动 Run 时写进环境的 Run 编号判断；这是防误操作，不是安全边界。
#   用户            run  resume  list  show  attach  stop  unlock
#   Main Run        begin  finish  spawn  wait  send  close      （用户本人也可调用 wait、send、close）
#   Delegated Run   report
# 尚未实现：attach、send；resume 目前只能接回 Main Run。
#
# 待实现：读 aor.control.env，把「激活 Workdir 上已有的 Project 绑定」作为参数传给 agentctl；本机没有
# env 时直接启动。目前一律不激活，Job 记录里注明「未激活」。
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
        about = "受管 Run：按 Role 启动 agent、委派、记录";
      }
      // (
        if automation == null then
          { unavailable = "需要 ai.automation"; }
        else
          {
            actions = [
              (action "run" "在当前 pane 启动 Main Run；--role 指定 Role，--bare 不带 Role")
              (action "resume" "把丢失的 Main Run 接回来")
              (action "list" "列出 Job")
              (action "show" "查看一个 Job 或 Run 的记录")
              (action "stop" "结束一个 Job；--force 终止还没结束的 Delegated Run")
              (action "unlock" "强制清除当前 Root 的占用登记和 Task 锁（只限用户）")
              (action "begin" "登记一个 Task（Playbook 的第一步）")
              (action "finish" "结束当前 Task；--abandon 表示放弃")
              (action "spawn" "委派一个 Delegated Run")
              (action "wait" "等待 Delegated Run 的状态变化")
              (action "close" "关闭 Delegated Run 的 pane")
              (action "report" "回报这一轮的结果，正文从标准输入读取（Delegated Run）")
            ];
          }
      );
    };
}
