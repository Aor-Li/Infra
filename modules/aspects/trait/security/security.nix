# 提供：访问控制——密钥分发与密码管理。
#
# 问：谁能访问什么？
#   secrets/      sops：密钥分发的唯一来源
#   password.nix  密码管理器
#   预留：auth.nix（sudo / polkit / PAM / 生物识别）、agent.nix（gpg-agent / ssh-agent / yubikey）、
#         hardening.nix；CA 证书这类被多方共享的信任资源也归这里
{ den, ... }:
{
  den.aspects.security.includes = [
    den.aspects.security.password
    den.aspects.security.secrets
  ];
}
