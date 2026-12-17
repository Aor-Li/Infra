# 提供：Pi Coding Agent CLI 本体。
{ inputs, ... }:
{
  den.aspects.ai.harness.pi.homeManager =
    { pkgs, ... }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;
    in
    {
      programs.pi-coding-agent = {
        enable = true;
        package = inputs.llm-agents.packages.${system}.pi;
      };
    };
}
