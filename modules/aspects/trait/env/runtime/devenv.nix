# 关掉它你会失去：devenv 本体、进入已绑定目录时自动激活 Env 的 shell hook，
# 以及把代码仓绑定到 Project 的 devenv-deploy（顺带给 VSCode 写好 clangd 配置）。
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
# 两份都链在 ~/.local/share/infra-env/ 下，绑定记录的是这个稳定路径，所以 fixed 会随每次 switch 前进。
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
      shells =
        let
          shell =
            infra: name: project:
            pkgs.runCommand "infra-env-${name}"
              {
                yaml = builtins.toJSON {
                  inputs = {
                    infra.url = "path:${infra}";
                    nixpkgs.follows = "infra/${project.nixpkgs}";
                  };
                  allow_unfree = project.allowUnfree;
                };
                nix = "{ inputs, ... }: { imports = [ inputs.infra.devenvModules.${lib.strings.escapeNixIdentifier name} ]; }\n";
                passAsFile = [
                  "yaml"
                  "nix"
                ];
              }
              ''
                mkdir -p $out
                cp $yamlPath $out/devenv.yaml
                cp $nixPath $out/devenv.nix
              '';
          mode = infra: pkgs.linkFarm "infra-env" (lib.mapAttrs (shell infra) projects);
        in
        pkgs.linkFarm "infra-env-shells" {
          fixed = mode "${inputs.self}";
          live = mode config.lib.repo.root;
        };

      shellsDir = "${config.xdg.dataHome}/infra-env";

      devenv-deploy = pkgs.writeShellApplication {
        name = "devenv-deploy";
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
            echo "Usage: devenv-deploy [--live] <project>" >&2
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
            echo "note: 绑定在工作区上；调试完 switch 一次，再执行 devenv-deploy $project 绑回固定版本" >&2
          fi
        '';
      };
    in
    {
      home.packages = [
        pkgs.devenv
        devenv-deploy
      ];

      xdg.dataFile."infra-env".source = shells;

      # devenv 自带的目录 hook：进入已 allow 的目录时激活环境。fish 的包里没有 vendor_conf.d，三种 shell 都显式挂上。
      programs.bash.initExtra = ''eval "$(${lib.getExe pkgs.devenv} hook bash)"'';
      programs.zsh.initContent = ''eval "$(${lib.getExe pkgs.devenv} hook zsh)"'';
      programs.fish.interactiveShellInit = "${lib.getExe pkgs.devenv} hook fish | source";
    };
}
