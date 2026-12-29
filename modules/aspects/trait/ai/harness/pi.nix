# 提供：Pi Coding Agent CLI 本体。
{ inputs, ... }:
{
  den.aspects.ai.harness.pi.homeManager =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;
    in
    {
      home.file."${config.programs.pi-coding-agent.configDir}/skills/rex" =
        lib.mkIf (config.aor.agent.skills ? rex)
          {
            source = config.aor.agent.skills.rex;
          };
      programs.pi-coding-agent = {
        enable = true;
        package = inputs.llm-agents.packages.${system}.pi;
      };
    };
}
