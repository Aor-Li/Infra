# 提供：这台机器常驻对外提供的服务。不进基线，由 entity 按需 include 具体叶子。
#
# 问：这台机器常驻提供什么？
#   remote/  sunshine / rustdesk
#   sync/    与外部系统保持同步：Notes ↔ Obsidian Sync 的远程库；由 entity 显式 include
#   预留：container.nix（docker / podman daemon）、storage/（syncthing / nfs / samba）、web/、media/、
#         monitor/、backup/
{ den, ... }:
{
  den.aspects.service.includes = [
    den.aspects.service.remote
  ];
}
