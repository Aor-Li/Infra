{ den, lib, ... }:
{
  den.aspects.dev.shell = {
    settings.execFish = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        让交互式 bash 在 rc 末尾 exec 成 fish。给改不了登录 shell 的 standalone home 用
        （集群节点上的账号没有 chsh 权限）；有 den host 的机器走 users/aor 的 user-shell。
        从 fish 里手动敲 bash、`bash -c`、以 `bash --posix` 启动（Rex 恢复程序时用）、或设了 NO_FISH=1 时不切换。
      '';
    };

    includes = [
      den.aspects.dev.shell.prompt
      den.aspects.dev.shell.terminal
      den.aspects.dev.shell.multiplexer
      den.aspects.dev.shell.util
    ];

    nixos =
      { pkgs, ... }:
      {
        environment.systemPackages = with pkgs; [
          bash
          fish
        ];
      };

    darwin =
      { pkgs, ... }:
      {
        environment.systemPackages = [ pkgs.fish ];
        environment.shells = [ pkgs.fish ];
      };

    homeManager =
      {
        config,
        lib,
        settings,
        ...
      }:
      {
        programs.bash.enable = true;
        programs.fish.enable = true;
        programs.zsh.enable = true;

        home.sessionVariables.COLORTERM = "truecolor";
        systemd.user.sessionVariables.COLORTERM = "truecolor";

        # hack: zsh warning work around
        programs.zsh.dotDir = "${config.xdg.configHome}/zsh";

        # 本机局部钩子：交互式 shell 最后 source 一个 nix 不管的文件（不存在就跳过）。
        # 给"只对这台机器成立、又不该进仓库"的环境用，比如集群共享的 /nfs/aor/.env.sh。
        # 不做成 settings：这类内容本来就不该进仓库，文件存不存在天然就是按机器的。
        programs.bash.initExtra = lib.mkMerge [
          (lib.mkAfter ''
            [ -r "$HOME/.bashrc.local" ] && . "$HOME/.bashrc.local"
          '')

          # 改不了登录 shell 时用 bash 跳板进 fish。排在 .bashrc.local 之后：
          # 那里 export 的环境（/nfs/aor/.env.sh 的 PATH 等）由 fish 继承。
          (lib.mkIf settings.dev.shell.execFish (
            lib.mkOrder 2000 ''
              # 以 `bash --posix` 启动时不切换：Rex server 重启后恢复 pane 里的程序，是用 `bash --posix` 起登录
              # shell，由它自己的 rc 文件转而 source 用户的启动文件，读完之后把程序作为前台任务启动。
              # 这时换成 fish，Rex 就放弃恢复，pane 里只剩一个 shell（实测 2026-12-10，Rex 1.0.2-preview.1）。
              # 读到这里时 posix 模式已经被那个 rc 关掉，所以看启动参数而不是 SHELLOPTS。
              # 代价：恢复出来的程序退出后落在 bash 里。
              if [[ -z ''${NO_FISH-} && -z ''${BASH_EXECUTION_STRING-} ]] \
                && [[ "$(ps -o args= -p $$ 2>/dev/null)" != *" --posix"* ]] \
                && [[ "$(ps -o comm= -p "$PPID" 2>/dev/null)" != fish ]]; then
                shopt -q login_shell && exec ${lib.getExe config.programs.fish.package} --login
                exec ${lib.getExe config.programs.fish.package}
              fi
            ''
          ))
        ];
        programs.zsh.initContent = lib.mkAfter ''
          [ -r "$HOME/.zshrc.local" ] && . "$HOME/.zshrc.local"
        '';
        programs.fish.interactiveShellInit = lib.mkAfter ''
          test -r "$HOME/.config/fish/local.fish"; and source "$HOME/.config/fish/local.fish"
        '';
      };
  };
}
