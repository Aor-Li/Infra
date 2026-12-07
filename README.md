# Infra

个人 Nix flake 配置，统一管理多台设备的 **NixOS / nix-darwin** 系统与 **home-manager** 家目录环境
（nixos / darwin 主机上 home-manager 作为系统模块运行，随系统 switch 一起生效；
没有 den host 的机器才用 standalone home）。

## 整体架构

- **dendritic 模式**：基于 [`flake-parts`](https://github.com/hercules-ci/flake-parts)，通过 [`import-tree`](https://github.com/denful/import-tree) 自动导入 `modules/` 下的**所有** `.nix` 文件，无需手动维护 `imports` 列表。
- **`flake.nix` 自动生成**：根 [`flake.nix`](flake.nix) 顶部标注 `DO-NOT-EDIT`，其 `inputs` 块由 [`flake-file`](https://github.com/vic/flake-file) 汇总各模块声明的 `flake-file.inputs` 生成。修改依赖后用 `nix run .#write-flake` 重新生成。
- **`den` 框架**：借助 [`den`](https://github.com/vic/den) 的 dendritic 模块，用 host / user / home 的抽象来组织多设备配置。

## 目录结构

完整的归属规则见 [`AGENTS.md`](AGENTS.md)。

```
modules/
├── flakes/         # 配置 flake 本身：外部 input + 顶层 flakeModule（见该目录 README）
├── meta/           # 框架层：schema（host / home 的选项）、aspect-settings 与 env-class
└── aspects/
    ├── default/    # 基线：所有实体都吃到的 den.default
    ├── entity/     # 谁：hosts/、users/、homes/（standalone）与 devices/（外部设备）；每台机器的声明在各自目录（见下表）
    └── trait/      # 配什么：nix / system / network / security / desktop / dev / ai / app / service / env
```

## 设备清单

每台机器在 [`modules/aspects/entity/`](modules/aspects/entity) 下自己的目录里声明，这张表是手维护的总览：

| 主机 | 平台 | virt | 角色 | 系统 | include 的可选面向 |
| --- | --- | --- | --- | --- | --- |
| [Enten](modules/aspects/entity/hosts/Enten/default.nix) | x86_64-linux | none | desktop | nixos | desktop + app |
| [Magatsumi](modules/aspects/entity/hosts/Magatsumi/default.nix) | aarch64-darwin | none | laptop | darwin | aerospace + app |
| [Kumeyuri](modules/aspects/entity/hosts/Kumeyuri/default.nix) | aarch64-darwin | none | laptop | darwin | aerospace + app |
| [Kuregumo](modules/aspects/entity/hosts/Kuregumo/default.nix) | aarch64-linux | vm | laptop | nixos | desktop + app |
| [Tobimune](modules/aspects/entity/hosts/Tobimune/default.nix) | x86_64-linux | none | server | nixos | desktop + app + 音频 + 蓝牙 |
| [aor@turbo-ai](modules/aspects/entity/homes/aor@turbo-ai/default.nix) | x86_64-linux | — | standalone home | Ubuntu | Rex + infra hardware + AliCloud SSH |
| [aor@ali-cloud](modules/aspects/entity/homes/aor@ali-cloud/default.nix) | x86_64-linux | — | standalone home | Ubuntu 24.04 | Rex |

## Tailscale 私有网络

五台 NixOS / Darwin 主机显式 include Tailscale；配置与首次登录步骤见
[`trait/network/vpn/tailscale.nix`](modules/aspects/trait/network/vpn/tailscale.nix) 的注释。
绿联 NAS 作为外部设备记录在
[`entity/devices/ugreen-nas`](modules/aspects/entity/devices/ugreen-nas/compose.yaml)。
iPhone（Rex app 的 SSH 公钥与网关上的转发服务）记录在
[`entity/devices/iphone`](modules/aspects/entity/devices/iphone/rex.pub)。

## 常用命令

```console
# 首次激活一台机器 / 一个 home
./scripts/bootstrap.sh Enten          # nixos-rebuild（home-manager 随系统一起激活）
./scripts/bootstrap.sh aor@turbo-ai   # Turbo AI 的 home-manager 配置
./scripts/bootstrap.sh aor@ali-cloud  # 阿里云的 home-manager 配置

# 修改 flake 依赖后，重新生成根 flake.nix
nix run .#write-flake

# 更新 den input
nix flake update den

# 静态检查
nix run nixpkgs#deadnix -- modules
nix run nixpkgs#statix -- check modules
nix run nixpkgs#nixfmt -- --check $(git ls-files 'modules/*.nix')
```
