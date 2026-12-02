# aor 在个人机器之间互联用的 SSH 身份：一把共享的 ed25519 密钥对。
#
# 公钥写在同目录 default.nix 的 authorizedKeys 里，所有开 sshd 的 NixOS 主机都接受它。
# 私钥是同目录 ssh-secrets.yaml 的 key 字段，由 sops 在客户端解密到 ~/.ssh/interconnect_ed25519。
#
# 私钥不放进 den.aspects.aor 本身：那会连带分发给叠加在 aor 之上的 standalone home
# （TurboAI 集群、AliCloud），它们不是个人机器。改由个人机器的连接 aspect（如
# den.aspects.Tobimune.provides.ssh）include 这里，谁 include 了个人机器的连接，谁才拿到私钥。
#
# 轮换：ssh-keygen 生成新密钥对，用 sops 替换 ssh-secrets.yaml 的 key，同时替换 default.nix 里的公钥，
# 然后各机器 switch（先 switch 开 sshd 的主机，否则客户端换了钥匙，服务端还不认）。
{ den, ... }:
{
  den.aspects.aor.provides.ssh-identity = {
    includes = [ den.aspects.security.secrets ];

    homeManager =
      { config, ... }:
      {
        # 固定路径（而非 sops 默认的运行时目录），手动 ssh / scp 时也能用 -i 指定。
        # 连接 aspect 里的 identityFile 要写同一个路径。
        sops.secrets."ssh/aor/interconnect" = {
          sopsFile = ./ssh-secrets.yaml;
          key = "key";
          mode = "0400";
          path = "${config.home.homeDirectory}/.ssh/interconnect_ed25519";
        };
      };
  };
}
