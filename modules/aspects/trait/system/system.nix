# 提供：登录之前就要成立的系统层。
#
# 问：登录之下的哪一层？
#   boot/       bootloader / kernel / initrd
#   hardware/   显卡 / 音频 / 蓝牙 / 打印机 / 外设
#   platform/   只有某个平台才存在的东西，边界见 platform/platform.nix
#   power/      休眠 / 电源策略
#   locale.nix  时区 / i18n
#   fonts.nix   theme.nix   终端与桌面共享的资源，故在 system 而非 desktop
#   tools.nix   救机级基础工具
#   xdg.nix
{ den, ... }:
{
  den.aspects.system.includes = [
    den.aspects.system.boot
    den.aspects.system.hardware
    den.aspects.system.platform
    den.aspects.system.power

    den.aspects.system.fonts
    den.aspects.system.locale
    den.aspects.system.theme
    den.aspects.system.tools
    den.aspects.system.xdg
  ];
}
