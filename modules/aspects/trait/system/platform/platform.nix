# 提供：只有某个平台才存在的东西（nixos-wsl 模块、darwin 的 `system.defaults`、Linux 特有内核参数）。
#
# 这是平台唯一进目录树的地方。某个功能在这个平台上的写法归功能自己的 trait，用 class 表达：
# ghostty 在 darwin 用 homebrew 装，写在 dev/shell/terminal/ghostty.nix 的 `darwin` class 里。
{ den, ... }:
{
  den.aspects.system.platform.includes = [
    den.aspects.system.platform.mac
    den.aspects.system.platform.wsl
  ];
}
