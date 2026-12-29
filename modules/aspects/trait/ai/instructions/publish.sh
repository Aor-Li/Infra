#!/usr/bin/env bash
set -euo pipefail

dir=$1
mkdir -p -- "$dir"
publish() (
    src=$1 dest=$2
    if [[ -L "$dest" || ( -e "$dest" && ! -f "$dest" ) ]]; then
        echo "拒绝覆盖非普通文件 $dest" >&2
        exit 1
    fi
    if cmp -s "$src" "$dest"; then
        exit 0
    fi
    # 其他节点可能正在读，临时文件与目标放在同一文件系统内。
    tmp=$(mktemp "$dir/.instructions.XXXXXXXX")
    trap 'rm -f -- "$tmp"' EXIT
    install -m 0644 -- "$src" "$tmp"
    mv -fT -- "$tmp" "$dest"
)
publish "$2" "$dir/AGENTS.md"
publish "$3" "$dir/CLAUDE.md"
