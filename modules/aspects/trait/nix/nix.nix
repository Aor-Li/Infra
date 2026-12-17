# 提供：nix 工具链自身的配置。
#
# 问：nix 工具链的哪一部分？
#   conf.nix          substituters / features / gc / optimise
#   home-manager.nix  集成方式
#   nix-ld.nix
#   tool/             nh / nix-index / nix-output-monitor
{ den, ... }:
{
  den.aspects.nix.includes = [
    den.aspects.nix.conf
    den.aspects.nix.nix-ld
    den.aspects.nix.home-manager
    den.aspects.nix.tool
  ];
}
