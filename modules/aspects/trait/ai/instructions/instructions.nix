# 提供：集群的全局 Agent 指令，供 Codex、OpenCode 和 Claude Code 共用。
#
# 仅在使用集群规则的实体上 include。共享盘只存普通文件，其他节点未必有发布机的
# /nix/store 或 Infra 工作树。各节点的 home 链接可以经过本机 store。
# Codex 和 managed-home.py 都要求 .rules 是普通文件。仅覆盖专用文件，
# default.rules 留给本机后续审批。旧节点先解除 rules 目录的共享软链，避免跨机写入。
{ lib, ... }:
{
  den.aspects.ai.instructions = {
    settings.sharedDirectory = lib.mkOption {
      type = lib.types.strMatching "/.+";
      description = "发布集群 AGENTS.md 和 Claude 导入文件的共享目录。";
    };

    homeManager =
      {
        config,
        lib,
        settings,
        pkgs,
        ...
      }:
      let
        dir = settings.ai.instructions.sharedDirectory;
        link = name: config.lib.file.mkOutOfStoreSymlink "${dir}/${name}";
        claude = pkgs.writeText "CLAUDE.md" ''
          @${dir}/AGENTS.md

          `~/.claude/settings.json` 由每台机器独立维护。单机补充指令从下面的文件导入。

          @~/.claude/CLAUDE.local.md
        '';
      in
      {
        home.file.".codex/AGENTS.md".source = link "AGENTS.md";
        xdg.configFile."opencode/AGENTS.md".source = link "AGENTS.md";
        home.file.".claude/CLAUDE.md".source = link "CLAUDE.md";

        home.activation.codexClusterRules = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if [ -L "$HOME/.codex/rules" ]; then
            errorEcho "请先将 ~/.codex/rules 从共享软链迁移为本机目录"
            exit 1
          fi
          run mkdir -p "$HOME/.codex/rules"
          run install -m 0600 -T ${./infra-cluster.rules} "$HOME/.codex/rules/infra-cluster.rules"
        '';

        home.activation.publishAgentInstructions =
          lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ]
            ''
              run ${pkgs.bash}/bin/bash ${./publish.sh} ${lib.escapeShellArg dir} ${./cluster.md} ${claude}
            '';
      };
  };
}
