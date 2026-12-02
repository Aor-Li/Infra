# Tobimune 提供的 SSH 连接身份；由需要访问它的客户端显式 include。
#
# 只经 Tailscale 访问：地址写 Tailscale IP，不依赖 MagicDNS，也不把 tailnet 名写进仓库。
# 设备在 tailnet 里重新注册后 IP 会变，到 Tailscale 管理后台查新地址再改这里。
# 100.64.0.0/10 已在 network/proxy 的 Clash 规则里直连并排除出 TUN，切节点不会掐断，不需要 ssh-direct。
#
# 认证用 aor 的个人互联密钥（见 entity/users/aor/ssh.nix），include 本 aspect 即分发私钥。
{ den, ... }:
{
  den.aspects.Tobimune.provides.ssh = {
    includes = [
      den.aspects.aor.provides.ssh-identity
      (den.aspects.network.ssh.provides.target {
        name = "Tobimune";
        hostName = "100.100.224.31";
        user = "aor";
        # 与 entity/users/aor/ssh.nix 中 sops secret 的 path 一致
        identityFile = "~/.ssh/interconnect_ed25519";
        extraOptions = {
          ServerAliveInterval = 30;
          ServerAliveCountMax = 3;
        };
      })
    ];
  };
}
