# 问：在哪两个系统之间保持同步？
#   obsidian.nix  本机的 Notes ↔ Obsidian Sync 的远程库（无界面客户端）
#   todoist.nix   Notes 的 Task 笔记 ↔ Todoist；include 了 obsidian.nix
#
# 不在这里汇总 includes：同步服务只能在一台机器上跑，由 entity 显式 include 叶子。
#
# 这一层共享的是控制接口 aor.control.service（术语见 trait/cli/cli.nix）：本仓实现的常驻服务在这里登记
# 自己，`infra service` 读这张表做查看与启停。它是一张表而不是单个值，所以类型是 attrsOf、默认为空，
# 而不是别处的 nullOr。目前只有 sync 下的服务登记，所以声明放在这里；service 下出现别的本仓实现的服务时，
# 把声明上移到它们共同的上一层。上游程序自带单元的服务（sunshine 等）不登记，直接用 systemctl。
#
# 暂停：单元是声明式启用的，`systemctl --user stop` 停掉的单元会在下次重启或 switch 时回来。所以「停止」
# 由暂停标记表达——标记文件存在时单元的 ConditionPathExists 不成立，定时器和服务都不运行；标记放本机
# 状态目录，重启与 switch 都不会动它。写标记、删标记是 `infra service stop / start` 的事，登记的服务
# 自己负责给单元带上这个条件。
{
  den.aspects.service.sync.homeManager =
    { lib, ... }:
    {
      options.aor.control.service = lib.mkOption {
        default = { };
        description = "本仓实现的常驻服务，按名字索引；由各服务的 trait 填写，`infra service` 读取。";
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              about = lib.mkOption {
                type = lib.types.str;
                description = "一句话说明。";
              };
              unit = lib.mkOption {
                type = lib.types.str;
                description = "干活的 systemd user 服务单元名。";
              };
              timer = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "触发它的 systemd user 定时器单元名；null = 它是一直运行的进程，没有定时器。";
              };
              pauseFile = lib.mkOption {
                type = lib.types.str;
                description = "暂停标记的绝对路径；存在时它的单元都不运行。";
              };
              run = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "在前台跑一轮的程序，接受服务自己的参数；null = 不支持前台试跑。";
              };
              confirm = lib.mkOption {
                type = lib.types.nullOr (lib.types.listOf lib.types.str);
                default = null;
                description = "服务自己停下来等人确认时，放行用的命令行；null = 没有这种情况。";
              };
            };
          }
        );
      };
    };
}
