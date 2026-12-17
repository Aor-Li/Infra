# 提供：机器的引导入口——从磁盘启动到这份配置。
{ lib, ... }:
{
  den.aspects.system.boot =
    { host, ... }:
    {
      nixos = lib.mkIf (host.virt != "wsl") {
        boot.loader.systemd-boot.enable = true;
        boot.loader.efi.canTouchEfiVariables = true;
      };
    };
}
