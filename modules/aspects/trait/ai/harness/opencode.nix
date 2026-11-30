# 关掉它你会失去：OpenCode CLI 本体与桌面客户端。
{ inputs, ... }:
{
  den.aspects.ai.harness.opencode.darwin = {
    homebrew.casks = [ "opencode-desktop" ];
  };

  den.aspects.ai.harness.opencode.homeManager =
    { pkgs, ... }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;
    in
    {
      programs.opencode = {
        enable = true;
        package = inputs.llm-agents.packages.${system}.opencode;
      };
    };
}
