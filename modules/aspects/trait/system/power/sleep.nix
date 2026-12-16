# 关掉它：机器按平台默认策略自动休眠，无人值守的 server 会睡死、远程连接断开。
{ lib, ... }:
{
  den.aspects.system.power.sleep = {

    settings = {
      neverSleep = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          彻底禁止这台机器休眠。默认关闭：desktop / laptop 保留各自平台的默认行为，只有无人值守的 server 需要打开。
        '';
      };
    };

    nixos =
      { settings, ... }:
      lib.mkIf settings.system.power.sleep.neverSleep {
        # 禁掉四个 target 之后，任何组件都无法再发起休眠。
        systemd.targets = {
          sleep.enable = false;
          suspend.enable = false;
          hibernate.enable = false;
          hybrid-sleep.enable = false;
        };

        # 物理事件同样忽略：合盖、电源键、睡眠键、休眠键都不再触发 logind 动作。
        services.logind.settings.Login = {
          HandleLidSwitch = "ignore";
          HandleLidSwitchExternalPower = "ignore";
          HandlePowerKey = "ignore";
          HandleSuspendKey = "ignore";
          HandleHibernateKey = "ignore";
        };
      };

    # darwin 没有 systemd/logind，等价能力全在 systemsetup 一层：computer / harddisk 的 idle sleep
    # 对应上面的 systemd.targets，allowSleepByPowerButton 对应 HandlePowerKey。
    # 显示器熄屏不是休眠，不影响远程连接，保留平台默认（nixos 一侧同样不碰 DPMS）。
    # 合盖无法在这一层禁掉：笔记本只有接着电源和外接显示器时合盖才不睡。
    darwin =
      { settings, ... }:
      lib.mkIf settings.system.power.sleep.neverSleep {
        power.sleep = {
          computer = "never";
          harddisk = "never";
          allowSleepByPowerButton = false;
        };
      };
  };
}
