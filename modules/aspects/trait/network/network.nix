# 提供：连通性——联网、代理、SSH 与私有网络。
#
# 问：连通性的哪一层？
#   core.nix  hostname / DNS / NetworkManager
#   ssh/      客户端配置与 sshd；连接身份跟随 entity，见 ssh/README.md
#   vpn/      tailscale；由 entity 显式 include
#   proxy/    clash（分流 + 收敛程序）/ ssh-direct
#   预留：firewall.nix
{ den, ... }:
{
  den.aspects.network.includes = [
    den.aspects.network.core
    den.aspects.network.proxy
    den.aspects.network.ssh
  ];
}
