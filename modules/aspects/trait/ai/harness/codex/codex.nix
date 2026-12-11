# 关掉它你会失去：Codex CLI 本体、ACP 接入、桌面客户端、Matt Pocock skills、终端里子 agent 与长命令的运行指示、
# 受管 Run 在 Codex 上的启动方式，
# 以及 Rex server 重启后 Codex 会话的自动恢复。
{ inputs, ... }:
{
  # 桌面客户端用的是 chatgpt cask（ChatGPT.app，bundle id 已是 com.openai.codex）；
  # 另一个 codex-app cask 装的是独立的 Codex.app，两者别同时装。
  den.aspects.ai.harness.codex.darwin = {
    homebrew.casks = [ "chatgpt" ];
  };

  den.aspects.ai.harness.codex.homeManager =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;

      # Codex 只把主对话报给终端（OSC 7501 根记录），一轮结束就显示完成；这组 hook 把子 agent
      # 与跑得久的命令（含后台 terminal）补报成子记录，Rex 等终端据此继续显示运行中。
      # 同一组 hook 还用 OSC 7577 上报 `codex resume <会话 id>`，Rex server 重启后据此把会话接回来
      # （Claude Code 由 `rex skill setup` 装的 hook 上报，不需要这里管）。
      programStatus = pkgs.writers.writePython3Bin "codex-program-status" {
        flakeIgnore = [ "E501" ];
      } (builtins.readFile ./program-status/codex-program-status.py);

      hook = {
        type = "command";
        command = "${lib.getExe programStatus} hook";
        timeout = 5;
      };

      # 以插件形式加载 hook，不接管手工维护的 ~/.codex/hooks.json。
      # hook 要先信任才会跑：Codex 里 /hooks 审一次；脚本改动后 store 路径变了，需要重新审。
      programStatusPlugin = pkgs.runCommand "codex-plugin-program-status" { } ''
        install -Dm644 ${
          pkgs.writers.writeJSON "plugin.json" {
            name = "program-status";
            version = "0.1.0";
            description = "Report subagents, long-running commands (OSC 7501) and how to resume the session (OSC 7577) to the terminal";
          }
        } $out/.codex-plugin/plugin.json
        install -Dm644 ${
          pkgs.writers.writeJSON "hooks.json" {
            hooks = {
              SessionStart = [ { hooks = [ hook ]; } ];
              UserPromptSubmit = [ { hooks = [ hook ]; } ];
              SubagentStart = [ { hooks = [ hook ]; } ];
              SubagentStop = [ { hooks = [ hook ]; } ];
              PreToolUse = [
                {
                  matcher = "Bash";
                  hooks = [ hook ];
                }
              ];
              PostToolUse = [
                {
                  matcher = "Bash";
                  hooks = [ hook ];
                }
              ];
            };
          }
        } $out/hooks/hooks.json
      '';

      # ── 受管 Run 的启动说明（格式见 ../harness.nix）─────────────────────────────────────────────
      # 事实来自 Codex 0.174.0 的源码与帮助（2026-12-11 查阅）、本机的 `codex sandbox` 探测和第 4 片的第 3 层验收
      # （同日，真实会话）。验收里确认过的：Role 经 developer_instructions 生效、`--` 之后的初始输入、
      # 会话编号回报、`codex resume` 接回原对话、不同账号目录的会话并存、沙箱里能回报。没有出现过的：
      # 确认框（PermissionRequest）和沙箱拦下一次真实写入。
      # 每个账号目录第一次启动时，用户要各做一次目录信任和 hook 审核（hook 的信任按配置目录的路径记）。
      #   - 会话编号不能在启动时指定，由 SessionStart hook 的输入给出（session_id）。这个 hook 在第一轮开始时
      #     才触发：带初始输入启动时立刻触发，不带时要等用户发出第一条消息。恢复是 `codex resume <编号>`，
      #     它接受和启动时相同的选项。
      #   - Role 说明用 `-c developer_instructions=…` 追加（model_instructions_file 是替换整个基础提示，不用）。
      #     它不随会话保存，resume 时要再传一次。
      #   - 默认 TUI 会连到共享的后台 app-server，那边不继承这个进程的环境变量，hook 也就拿不到 Run 的身份。
      #     --no-daemon 让它内嵌运行；带了非 features 的 -c 时本来也会内嵌，这里显式写上。
      #   - 没有按次叠加 skill 或插件的参数，所以 Playbook 插件还没有 Codex 的形态：Codex 可以当 Delegated Run，
      #     当 Main Run 时没有 /infra:<名字>。待 skill 切片解决。
      #   - 只读：workspace-write 沙箱默认放开启动目录、/tmp、$TMPDIR 和用户配置里的 writable_roots，后三样用 -c
      #     关掉，只剩启动目录（即 Run 目录）。内置的 apply_patch 同样受这个沙箱约束。探测结果：写 Run 目录成功，
      #     写 Root 其它位置和 Root 之外报 Read-only file system，`infra` 可以执行，网络不通。
      #   - 停下来等用户：PermissionRequest 在需要批准的那一刻触发，用户配置了自动审查时它也触发，随后多半被
      #     自动放行，所以配一个宽限期（attention_grace）；PostToolUse 和 UserPromptSubmit 清标记。
      #     一轮因 API 错误结束时没有对应的事件（Stop 只在正常结束时触发），failure 没有接。
      # hook 以插件的形式常驻（下面的 managed-run），不是受管 Run 时立刻退出。hook 要先信任才会跑：信任记的是
      # 「定义所在的路径 + 命令」，所以命令用 home 下固定的路径，换代之后不用重新审；每个账号目录看到的插件路径
      # 不同，要各审一次（Codex 里 /hooks）。
      runHookPath = "${config.xdg.dataHome}/infra/agent/codex-run-hook";
      runHook = pkgs.writeShellApplication {
        name = "codex-managed-run-hook";
        runtimeInputs = [ pkgs.jq ];
        text = ''
          [ -n "''${INFRA_AGENT_RUN:-}" ] || exit 0
          payload=$(cat)
          case "$(jq -r '.hook_event_name // empty' <<<"$payload")" in
            SessionStart) ${toString config.aor.agent.sessionReport} "$(jq -r '.session_id' <<<"$payload")" ;;
            PermissionRequest) ${toString config.aor.agent.attention} permission ;;
            PostToolUse | UserPromptSubmit) ${toString config.aor.agent.attention} clear ;;
          esac
        '';
      };
      runHookEntry = [
        {
          hooks = [
            {
              type = "command";
              command = runHookPath;
              timeout = 5;
            }
          ];
        }
      ];
      managedRunPlugin = pkgs.runCommand "codex-plugin-managed-run" { } ''
        install -Dm644 ${
          pkgs.writers.writeJSON "plugin.json" {
            name = "managed-run";
            version = "0.1.0";
            description = "Report the session id and approval prompts of managed Runs (infra agent)";
          }
        } $out/.codex-plugin/plugin.json
        install -Dm644 ${
          pkgs.writers.writeJSON "hooks.json" {
            hooks = lib.genAttrs [ "SessionStart" "PermissionRequest" "PostToolUse" "UserPromptSubmit" ] (
              _: runHookEntry
            );
          }
        } $out/hooks/hooks.json
      '';
      managed = config.aor.agent.attention != null && config.aor.agent.sessionReport != null;

      # 启动命令的每一项都会经程序做占位符替换，说明文字里的花括号要转义。
      literal = lib.replaceStrings [ "{" "}" ] [ "{{" "}}" ];
      readOnly = [
        "-s"
        "workspace-write"
        "-c"
        "sandbox_workspace_write.writable_roots=[]"
        "-c"
        "sandbox_workspace_write.exclude_slash_tmp=true"
        "-c"
        "sandbox_workspace_write.exclude_tmpdir_env_var=true"
      ];
      renderRole =
        _: role:
        let
          read = role.access == "read";
          text =
            role.instructions
            + lib.optionalString (role.skills != [ ]) ''

              这个 Role 该用的 skill：${lib.concatStringsSep "、" role.skills}。
            '';
        in
        {
          inherit (role) access delegates;
          cwd = if read then "run_dir" else "workdir";
          argv = [
            "codex"
            "--no-daemon"
            "-c"
            "developer_instructions=${literal (builtins.toJSON text)}"
          ]
          ++ lib.optionals read readOnly
          ++ lib.optionals (role.approval == "ask") [
            "-a"
            "on-request"
            "-c"
            "approvals_reviewer=\"user\""
          ]
          ++ [
            "--"
            "{prompt}"
          ];
        };

      # 不用 programs.codex.plugins：它把个人 marketplace 写到 ~/.agents/plugins/marketplace.json，
      # 而集群机器上 ~/.agents 是指向共享目录 /nfs/aor/agents 的软链。这里改成一个放在 store
      # 里的本地 marketplace，config.toml 只登记它的路径；插件按 Codex 的安装布局复制进
      # plugins/cache/<marketplace>/<plugin>/local（本地插件的版本目录固定叫 local，有它时优先于其它版本目录）。
      marketplaceName = "infra";
      marketplace = pkgs.runCommand "codex-marketplace-${marketplaceName}" { } ''
        mkdir -p $out/plugins
        cp -r ${programStatusPlugin} $out/plugins/program-status
        cp -r ${managedRunPlugin} $out/plugins/managed-run
        install -Dm644 ${
          pkgs.writers.writeJSON "marketplace.json" {
            name = marketplaceName;
            interface.displayName = "Infra";
            plugins = [
              {
                name = "managed-run";
                source = {
                  source = "local";
                  path = "./plugins/managed-run";
                };
                policy = {
                  installation = "INSTALLED_BY_DEFAULT";
                  authentication = "ON_INSTALL";
                };
                category = "Productivity";
              }
              {
                name = "program-status";
                source = {
                  source = "local";
                  path = "./plugins/program-status";
                };
                policy = {
                  installation = "INSTALLED_BY_DEFAULT";
                  authentication = "ON_INSTALL";
                };
                category = "Productivity";
              }
            ];
          }
        } $out/.agents/plugins/marketplace.json
      '';
    in
    {
      programs.codex = {
        enable = true;
        package = inputs.llm-agents.packages.${system}.codex;
        # 只安装正式的两组 skills；各项保留整个目录，连同脚本和参考资料一起链接。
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
        marketplaces.${marketplaceName} = marketplace;
        settings = {
          features.plugin_hooks = true;
          plugins."program-status@${marketplaceName}".enabled = true;
          plugins."managed-run@${marketplaceName}".enabled = managed;
        };
        # config.toml 里有 Codex 自己写的状态（hook 信任记录、项目信任等），只合并、不接管
        mutableSettings = true;
      };

      aor.agent.launch.codex = lib.mkIf managed {
        session = {
          reported = true;
          new = [ ];
          resume = [
            "resume"
            "{session}"
          ];
        };
        attention_grace = 8;
        bare.argv = [
          "codex"
          "--no-daemon"
        ];
        roles = lib.mapAttrs renderRole config.aor.agent.roles;
        # 账号（形态见 ../../account/account.nix）：ChatGPT 登录会轮换并写回 auth.json，只能是「登录」形态，
        # 靠 CODEX_HOME 指向账号目录按进程生效。共用的是配置类条目（Codex 写 config.toml 时跟随符号链接写到
        # 目标上）；会话、历史、SQLite 状态和缓存留在账号目录，不能跨目录共用。
        account = {
          home = {
            env = "CODEX_HOME";
            base = "${config.home.homeDirectory}/.codex";
            share = [
              "config.toml"
              "AGENTS.md"
              "hooks.json"
              "hooks"
              "skills"
              "rules"
              "plugins"
            ];
            proof = "auth.json";
          };
          login = [
            "codex"
            "login"
          ];
        };
      };

      home.file."${lib.removePrefix "${config.home.homeDirectory}/" runHookPath}".source =
        lib.getExe runHook;

      # 插件要以真文件的形式放进 Codex 的安装布局，不能用 home.file 链接过去（0.174.0 源码，实测 2026-12-11）：
      #   - 找已安装的版本时不跟随符号链接（core-plugin-common/src/installed.rs 用 DirEntry::file_type），
      #     版本目录是链接等于没装；
      #   - 清单 plugin.json 是符号链接时被拒绝（utils/plugins/src/plugin_namespace.rs）。
      # 两种情况都不报错，表现为插件的 hook 不出现在 /hooks 里、也不执行。所以每次激活时复制一份。
      home.activation.codexInfraPlugins = lib.hm.dag.entryAfter [ "linkGeneration" ] (
        lib.concatMapStrings
          (plugin: ''
            run rm -rf "$HOME/.codex/plugins/cache/${marketplaceName}/${plugin.name}/local"
            run mkdir -p "$HOME/.codex/plugins/cache/${marketplaceName}/${plugin.name}"
            run cp -rL --no-preserve=mode ${plugin.source} "$HOME/.codex/plugins/cache/${marketplaceName}/${plugin.name}/local"
          '')
          [
            {
              name = "program-status";
              source = programStatusPlugin;
            }
            {
              name = "managed-run";
              source = managedRunPlugin;
            }
          ]
      );

      # ACP adapter 当前主要供 Obsidian 的 Agent 插件启动 Codex。
      home.packages = [ inputs.llm-agents.packages.${system}.codex-acp ];
    };
}
