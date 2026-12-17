# 提供：图形会话的基础设施。日常使用的软件归 app/（niri 在这里，obsidian 在 app/）。
#
# 问：图形会话的哪一部分？
#   session/     compositor / display manager / portal
#   shell/       顶栏 / 通知 / launcher
#   input/       输入法 / 键鼠 / 手势
#   appearance/  光标 / 壁纸 / GTK-Qt 一致性；配色归 system/theme.nix
{ den, ... }:
{
  den.aspects.desktop.includes = [
    den.aspects.desktop.session
    den.aspects.desktop.shell
    den.aspects.desktop.input
    den.aspects.desktop.appearance
  ];
}
