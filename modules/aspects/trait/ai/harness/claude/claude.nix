# 关掉它你会失去：Claude Code CLI 本体、Claude 桌面客户端、Matt Pocock skills，以及终端里后台任务的运行指示。
{ inputs, ... }:
{
  den.aspects.ai.harness.claude.darwin = {
    homebrew.casks = [ "claude" ];
  };

  den.aspects.ai.harness.claude.homeManager =
    { pkgs, lib, ... }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;

      # Claude Code 只把主对话报给终端（OSC 7501 根记录），这一轮一结束就显示完成；
      # 这组 hook 把 subagent、后台 Bash 与 Monitor 补报成子记录，Rex 等终端据此继续显示运行中。
      programStatus = pkgs.writeShellApplication {
        name = "claude-program-status";
        runtimeInputs = with pkgs; [
          coreutils
          findutils
          jq
          procps
          util-linux # setsid
        ];
        text = builtins.readFile ./program-status/claude-program-status.sh;
      };

      hook = {
        type = "command";
        command = "${lib.getExe programStatus} hook";
        timeout = 5;
      };

      # 以 personal plugin 的形式加载 hook：不需要接管手工维护的 settings.json
      programStatusPlugin = pkgs.runCommand "claude-program-status-plugin" { } ''
        install -Dm644 ${
          pkgs.writers.writeJSON "plugin.json" {
            name = "program-status";
            description = "Report subagents, background Bash and monitors to the terminal via OSC 7501";
          }
        } $out/.claude-plugin/plugin.json
        install -Dm644 ${
          pkgs.writers.writeJSON "hooks.json" {
            hooks = {
              SubagentStart = [ { hooks = [ hook ]; } ];
              SubagentStop = [ { hooks = [ hook ]; } ];
              # 主对话每轮结束（含因 API 错误结束）时补清没等到 SubagentStop 的 subagent 记录
              Stop = [ { hooks = [ hook ]; } ];
              StopFailure = [ { hooks = [ hook ]; } ];
              PostToolUse = [
                {
                  matcher = "Bash|Monitor|TaskStop|KillShell";
                  hooks = [ hook ];
                }
              ];
            };
          }
        } $out/hooks/hooks.json
      '';
    in
    {
      programs.claude-code = {
        enable = true;
        package = inputs.llm-agents.packages.${system}.claude-code;
        # 与 Codex 锁定同一份来源，安装到 Claude 自己的 skills 目录。
        skills = lib.mergeAttrsList (
          map
            (
              group:
              let
                directory = inputs.matt-pocock-skills.outPath + "/skills/${group}";
              in
              lib.mapAttrs (name: _: directory + "/${name}") (
                lib.filterAttrs (
                  name: type: type == "directory" && builtins.pathExists (directory + "/${name}/SKILL.md")
                ) (builtins.readDir directory)
              )
            )
            [
              "engineering"
              "productivity"
            ]
        );
        plugins.program-status = programStatusPlugin;
      };
    };
}
