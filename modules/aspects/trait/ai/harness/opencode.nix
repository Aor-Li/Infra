# 提供：OpenCode CLI 本体与桌面客户端。
{ inputs, ... }:
{
  den.aspects.ai.harness.opencode.darwin = {
    homebrew.casks = [ "opencode-desktop" ];
  };

  den.aspects.ai.harness.opencode.homeManager =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;
      themed = (config.stylix.enable or false) && (config.stylix.targets.opencode.enable or false);
    in
    {
      programs.opencode = {
        enable = true;
        package = inputs.llm-agents.packages.${system}.opencode;

        skills = builtins.intersectAttrs { rex = null; } config.aor.agent.skills;

        # OpenCode 2 把终端客户端的设置并进了 cli.json，而且会在 TUI 里改设置时回写它。
        # 留给 OpenCode 自己写，声明的部分经 OPENCODE_CLI_CONFIG_CONTENT 叠上去
        # （会话变量，switch 之后要重新登录才进到新开的 opencode 里）。
        mutableSettings = true;

        # stylix 的 opencode target 还在把主题名写进 OpenCode 2 已经不读的 tui.json：
        # 清掉那份，改从 cli.json 选中它生成的主题。stylix 改写 cli 之后删掉这两行。
        tui = lib.mkForce { };
        cli = lib.mkIf themed { theme.name = "stylix"; };
      };
    };
}
