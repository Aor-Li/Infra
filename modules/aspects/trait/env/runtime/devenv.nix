# 提供：devenv 本体、进入已绑定目录时自动激活 Env 的 shell hook，
# 以及把代码仓绑定到 Project 的绑定程序（顺带给 VSCode 写好 clangd 配置）。
#
# 绑定程序 env-bind 不在 PATH 上：人的入口是 `infra env bind`（trait/cli/env 转调），它经控制接口
# aor.control.env 公开（术语见 trait/cli/cli.nix）。绑定是让 Env 成立的动作，所以实现留在这里；
# 外壳的目录布局是这个文件的内部细节，不对外承诺。
#
# 激活程序 env-activate 同样不在 PATH 上，经 aor.control.env.activate 公开：在指定目录激活已有的绑定后
# 执行一条命令，不重新绑定。它给不经过 shell hook 的启动者用（受管 Run，由 trait/cli/agent 传给 agentctl）。
#
# devenv 需要磁盘上有一个放着 devenv.yaml + devenv.nix 的目录。这两个文件不进仓库，由这里按
# env.projects 生成：yaml 把 Infra 声明为 input、让 nixpkgs 跟随 Project 指定的那个 flake input，
# nix 只有一行，导入 devenvModules.<name>。每个 Project 生成两份，区别只在 Infra 从哪读：
#
#   fixed  读本次 switch 时固定下来的那份 Infra（store 路径）。默认。改 Infra 的其他文件、
#          甚至写坏，都不影响已绑定的环境；Env 的定义改了之后要 switch 才生效。
#   live   读工作区。改完下次进目录即生效，用于调试或新建 Project；代价是 modules/ 下任何改动
#          都会让环境重新求值，Infra 有语法错误时进不了环境（devenv 不会回退到上一次成功的）。
#
# 两份都放在 ~/.local/share/infra-env/<fixed|live>/<name>/ 下，绑定记录的是这个稳定路径，
# 所以 fixed 会随每次 switch 前进。
# fixed 的外壳指向本仓库源码的 store 路径，home-manager 的产物因此包含它：任何提交都会产生一个新的
# home 代际，不能再用「构建产物路径不变」来验证纯重构。
# 这个位置早于「Infra 自己的用户级数据统一放 ~/.infra/<领域>/」的约定（2026-12-11），还没有搬：搬的话
# 每个已绑定的代码仓都要重新绑定，等用户决定。
{ config, inputs, ... }:
let
  inherit (config.env) projects;
in
{
  den.aspects.env.runtime.devenv.homeManager =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      # 逐个文件链接，不链整个目录：devenv 记录绑定时会把路径解析到底，目录本身若是指向 store 的
      # 软链，记下的就是某一次 switch 的 store 路径，之后既不前进、也会在垃圾回收后失效。
      shellFiles =
        let
          shell =
            mode: infra: name: project:
            lib.mapAttrs' (file: lib.nameValuePair "infra-env/${mode}/${name}/${file}") {
              "devenv.yaml".text = builtins.toJSON {
                inputs = {
                  infra.url = "path:${infra}";
                  nixpkgs.follows = "infra/${project.nixpkgs}";
                };
                allow_unfree = project.allowUnfree;
              };
              "devenv.nix".text =
                "{ inputs, ... }: { imports = [ inputs.infra.devenvModules.${lib.strings.escapeNixIdentifier name} ]; }\n";
            };
          mode = name: infra: lib.concatMapAttrs (shell name infra) projects;
        in
        mode "fixed" "${inputs.self}" // mode "live" config.lib.repo.root;

      shellsDir = "${config.xdg.dataHome}/infra-env";

      bind = pkgs.writeShellApplication {
        name = "env-bind";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.git
          pkgs.gnugrep
          pkgs.jq
          pkgs.devenv
        ];
        text = ''
          mode=fixed
          if [ "''${1:-}" = "--live" ]; then
            mode=live
            shift
          fi

          if [ "$#" -ne 1 ]; then
            echo "用法：infra env bind [--live] <project>" >&2
            echo "  默认绑定到上次 switch 固定的那份 Infra；--live 绑定到工作区（调试 Env 时用）。" >&2
            echo "可用的 Project：${lib.concatStringsSep " " (lib.attrNames projects)}" >&2
            exit 1
          fi

          project="$1"
          src="${shellsDir}/$mode/$project"

          if [ ! -f "$src/devenv.nix" ]; then
            echo "error: Project 不存在：$project" >&2
            echo "可用的 Project：${lib.concatStringsSep " " (lib.attrNames projects)}" >&2
            exit 1
          fi

          for f in devenv.nix devenv.yaml .envrc; do
            if [ -e "$f" ] || [ -L "$f" ]; then
              echo "error: 当前目录已有 $f；绑定方式下代码仓里不应有 devenv 配置，先移走它" >&2
              exit 1
            fi
          done

          devenv --from "path:$src" allow

          excludes=(/.devenv/ /devenv.lock)

          # VSCode（尤其 Remote-SSH）的扩展进程不经过 shell hook，拿不到 CLANGD_FLAGS。
          # 把 clangd 的路径与参数写进 .vscode/settings.json；clangd.path 指向 .devenv/profile 软链，
          # 环境重建后自动跟上。参数取自 Env 求值出的 CLANGD_FLAGS（dev.lang.clang 是唯一来源）。
          settings=.vscode/settings.json
          echo "evaluating Env（首次可能要几分钟）…"
          flags="$(devenv --from "path:$src" print-dev-env --json | jq -r '.variables.CLANGD_FLAGS.value // empty')"
          if [ -z "$flags" ]; then
            echo "skip $settings：该 Env 没有 CLANGD_FLAGS（Project 没有 include dev.lang.clang）"
          elif git ls-files --error-unmatch "$settings" >/dev/null 2>&1; then
            echo "warning: $settings 由上游仓库跟踪，不改它；clangd 参数需手动配置：$flags" >&2
          else
            patch="$(jq -n --arg path "$PWD/.devenv/profile/bin/clangd" --arg flags "$flags" \
              '{"clangd.path": $path, "clangd.arguments": ($flags | split(" ") | map(select(. != "")))}')"
            mkdir -p .vscode
            if [ ! -s "$settings" ]; then
              echo "$patch" >"$settings"
            elif merged="$(jq --argjson p "$patch" '. + $p' "$settings" 2>/dev/null)"; then
              echo "$merged" >"$settings"
            else
              echo "warning: $settings 不是纯 JSON（含注释？），没有合并；请手动加入：" >&2
              echo "$patch" >&2
            fi
            echo "clangd → $settings"
            excludes+=("/$settings")
          fi

          if git rev-parse --git-dir >/dev/null 2>&1; then
            exclude="$(git rev-parse --git-path info/exclude)"
            mkdir -p "$(dirname "$exclude")"
            touch "$exclude"
            for pattern in "''${excludes[@]}"; do
              grep -qxF "$pattern" "$exclude" || echo "$pattern" >>"$exclude"
            done
            echo "excluded: ''${excludes[*]} → $exclude"
          fi

          echo "bound: $PWD → $src（新开一个提示符或 cd 进来即激活）"
          if [ "$mode" = live ]; then
            echo "note: 绑定在工作区上；调试完 switch 一次，再执行 infra env bind $project 绑回固定版本" >&2
          fi
        '';
      };

      # 有没有绑定问 devenv 自己（hook-should-activate，shell hook 用的同一个内部命令，会向上找绑定过的
      # 祖先目录；升级 devenv 后若它改了，--check 会把所有目录都报成没有绑定）。激活用 `devenv shell`，
      # 和 hook 进目录时做的完全一样（含 enterShell 与 tasks），所以第一次要构建环境，之后走缓存。
      # 实测（2026-12-14，devenv 2.4.0）：`devenv shell -- <命令>` 把自己换成 bash 再运行命令，参数原样
      # 传递，终端和退出码都透传；它只认当前目录，所以先进绑定的目录，再用 env -C 回到调用者的目录。
      # Project 的 task 失败时 `devenv shell` 照样进环境并返回 0（只在 stderr 里报），所以 --check 再单独跑一次
      # devenv:enterShell 这个 task 看退出码：失败返回 1，结果有缓存，成功时约 0.2 秒（实测同上）。
      activate = pkgs.writeShellApplication {
        name = "env-activate";
        runtimeInputs = [ pkgs.devenv ];
        text = ''
          usage() {
            echo "用法：env-activate --check <目录> | env-activate <目录> -- <命令…>" >&2
            exit 2
          }

          bound() {
            [ -n "$(cd "$1" && devenv hook-should-activate 2>/dev/null)" ]
          }

          if [ "''${1:-}" = "--check" ]; then
            [ "$#" -eq 2 ] || usage
            bound "$2" || exit 3
            cd "$2"
            # 输出都走 stderr；devenv 自己的退出码不外传，免得和「没有绑定」的 3 撞上。
            devenv shell -- true >&2 || exit 1
            devenv tasks run devenv:enterShell >&2 || exit 1
            exit 0
          fi

          [ "$#" -ge 3 ] && [ "$2" = "--" ] || usage
          dir="$1"
          shift 2
          bound "$dir" || exit 3
          here="$PWD"
          cd "$dir"
          exec devenv shell -- ${lib.getExe' pkgs.coreutils "env"} -C "$here" "$@"
        '';
      };
    in
    {
      options.aor.control.env = lib.mkOption {
        default = null;
        description = "Env 的控制接口；null 表示本机没有进入 Env 的能力。";
        type = lib.types.nullOr (
          lib.types.submodule {
            options = {
              bind = lib.mkOption {
                type = lib.types.str;
                description = "绑定程序：`[--live] <project>`，在代码仓目录里执行。";
              };
              activate = lib.mkOption {
                type = lib.types.str;
                description = ''
                  激活程序，只激活已有的绑定：
                    --check <目录>        0 有绑定且环境可用；3 没有绑定；其它 有绑定但激活失败
                    <目录> -- <命令…>     在该目录的环境里、调用者的当前目录下执行命令
                '';
              };
              projects = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                description = "可绑定的 Project 名字。";
              };
            };
          }
        );
      };

      config = {
        aor.control.env = {
          bind = lib.getExe bind;
          activate = lib.getExe activate;
          projects = lib.attrNames projects;
        };

        home.packages = [ pkgs.devenv ];

        xdg.dataFile = shellFiles;

        # devenv 自带的目录 hook：进入已 allow 的目录时激活环境。fish 的包里没有 vendor_conf.d，三种 shell 都显式挂上。
        # 以 `bash --posix` 启动的 bash 不挂：Rex server 重启后恢复 pane 里的程序时就是这样起登录 shell，读完
        # 启动文件再把程序作为前台任务启动（见 trait/dev/shell/shell.nix 的 execFish）。pane 的目录有绑定时，
        # hook 会抢先在第一个提示符处进入 `devenv shell`，Rex 的程序就不再启动——受管 Run 接不回来，pane 里
        # 只剩一个环境里的 shell（实测 2026-12-14，Rex 1.0.2-preview.1、devenv 2.4.0）。受管 Run 的环境由
        # 恢复命令自己激活（env-activate），不靠 hook。代价：恢复出来的程序退出后，落到的 bash 不会自动激活。
        programs.bash.initExtra = ''
          if [[ "$(ps -o args= -p $$ 2>/dev/null)" != *" --posix"* ]]; then
            eval "$(${lib.getExe pkgs.devenv} hook bash)"
          fi
        '';
        programs.zsh.initContent = ''eval "$(${lib.getExe pkgs.devenv} hook zsh)"'';
        programs.fish.interactiveShellInit = "${lib.getExe pkgs.devenv} hook fish | source";
      };
    };
}
