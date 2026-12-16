#!/usr/bin/env bash
# 新机器上的引导：在 nix 的 flakes 还没启用、nix.conf 还没有镜像时，把部署流程跑起来。
#
# 用法：./scripts/bootstrap.sh [<配置名>] [--yes] [--json]
#   参数原样交给部署流程（Infra 的 flake 应用 `deploy`），流程、三种送达方式与取舍见
#   modules/aspects/trait/cli/entity/entity.nix。配置名是 nixosConfigurations / darwinConfigurations /
#   homeConfigurations 下的名字，如 Enten、Kumeyuri、aor@turbo-ai；省略时由流程列出来选。
#
# 这个脚本只做 nix 能用之前必须做的两件事，其余都在流程程序里：
#   1. 检查 nix 已安装。不代为安装——各平台装法差别太大。
#   2. 注入 NIX_CONFIG：新机器没 switch 过，没有 trait/nix/conf.nix 会写的那些设置。
#      entity.nix 里有同一份（nixConfig），改一处时两处一起改。
#
# 从 clone 下来的仓里运行时用这份仓；单独拿到脚本时（curl 下来）用 GitHub 上的那份。
set -euo pipefail

if ! command -v nix >/dev/null 2>&1; then
  echo "没有找到 nix：先安装 nix（https://nixos.org/download），再重新运行本脚本。" >&2
  exit 1
fi

export NIX_CONFIG="experimental-features = nix-command flakes
substituters = https://mirror.sjtu.edu.cn/nix-channels/store https://mirrors.ustc.edu.cn/nix-channels/store https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store https://nix-community.cachix.org https://cache.nixos.org/
extra-trusted-public-keys = cuda-maintainers.cachix.org-1:0dq3bujKpuEPMCX6U4WylrUDZ9JyUG0VpVZa7CNfq5E= nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd || true)"
if [ -n "$repo_root" ] && [ -f "$repo_root/flake.nix" ]; then
  flake="$repo_root"
else
  flake="github:Aor-Li/Infra"
fi

exec nix run "${flake}#deploy" -- "$@"
