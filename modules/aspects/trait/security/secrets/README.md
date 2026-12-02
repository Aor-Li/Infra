# secrets

基于 [sops-nix](https://github.com/Mic92/sops-nix) 的密钥管理。密文经 age 加密后**可安全入库**，
明文私钥与解密结果都不入库。

## 存储位置约定

| | 密文（入库） | age 私钥（不入库，手动放置） | 解密后明文 |
| --- | --- | --- | --- |
| **系统级** | [`entity/hosts/<hostName>/secrets.yaml`](../../../entity/hosts) | `/var/lib/sops-nix/key.txt` | `/run/secrets/<name>`（tmpfs） |
| **用户级** | [`entity/users/<userName>/secrets.yaml`](../../../entity/users) | `~/.config/sops/age/keys.txt` | `%r/secrets/<name>`（`%r` = `XDG_RUNTIME_DIR`） |
| **SSH 目标** | [`entity/{hosts,homes}/<entity>/ssh-secrets.yaml`](../../../entity) | 同用户级 | 同用户级，由 entity 连接定义显式设置 `sopsFile` |
| **SSH 互联身份** | [`entity/users/<userName>/ssh-secrets.yaml`](../../../entity/users) | 同用户级 | `~/.ssh/interconnect_ed25519`，见 [`aor/ssh.nix`](../../../entity/users/aor/ssh.nix) |

密文文件按主机名 / 用户名自动匹配（见 [`secrets.nix`](secrets.nix)）：主机 `Enten` 找
`entity/hosts/Enten/secrets.yaml`，用户 `aor` 找 `entity/users/aor/secrets.yaml`。
**文件不存在时自动跳过**（`pathExists` 兜底），因此可以先只创建需要的那个。

> 系统级刻意不使用 ssh host key 解密（`sops.age.sshKeyPaths = []`）——多数主机已按角色关闭 sshd
> （见 [`network/ssh/ssh.nix`](../../network/ssh/ssh.nix)），没有可用的 host key。

## 新增一个 secret

```console
# 1) 首次：生成 age 私钥（用户级）
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt          # 公钥填进 .sops.yaml

# 2) 在仓库根目录编辑密文（配置文件不在密文的父目录中，需显式指定）
sops --config modules/aspects/trait/security/secrets/.sops.yaml \
  modules/aspects/entity/users/aor/secrets.yaml
# 系统级则将路径换为 modules/aspects/entity/hosts/<hostName>/secrets.yaml
```

然后在需要它的**特性就近**声明，而不是集中写在这里，例如：

```nix
sops.secrets.anthropic_auth_token = { };
# 引用：config.sops.placeholder.anthropic_auth_token（模板）
#      config.sops.secrets.anthropic_auth_token.path（文件路径）
```

## 待办

- SSH 目标 [AliCloud](../../../entity/homes/aor@ali-cloud/ssh.nix) 和
  [TurboAI](../../../entity/homes/aor@turbo-ai/ssh.nix) 的地址与私钥随 entity 分发。
  `entity/users/aor/secrets.yaml` 保留 Clash 订阅清单；hosts 下还没有 secrets.yaml。
- [`ai/harness/claude`](../../ai/harness/claude/claude.nix) 的 provider 认证（`ANTHROPIC_AUTH_TOKEN`）
  待接 sops。
- [`network/vpn/tailscale.nix`](../../network/vpn/tailscale.nix) 首次入网使用实机交互登录；
  若以后需要无人值守注册，再通过 sops 提供 `authKeyFile`。
- [`.sops.yaml`](.sops.yaml) 中系统级规则暂用 aor 个人 key，待各主机生成 age key 后按主机拆分。
- 原 Nix settings 配置曾用 sops 模板注入 `github_access_token` 到 `nix.conf`（迁移时移除），
  需要时可接回。
