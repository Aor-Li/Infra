# 提供：Claude Code CLI 本体、Claude 桌面客户端、skill 的安装（来源见 ../../skill/）、MCP server 的接入（表见 ../../mcp/），以及终端里后台任务的运行指示。
{ inputs, ... }:
{
  den.aspects.ai.harness.claude.darwin = {
    homebrew.casks = [ "claude" ];
  };

  den.aspects.ai.harness.claude.homeManager =
    {
      config,
      pkgs,
      lib,
      ...
    }:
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

      # personal plugin 与 skill 共用 skills/ 目录，不能也叫 rex。
      rex = config.aor.rexIntegration or null;
      rexPlugin = pkgs.runCommand "claude-rex-hooks-plugin" { } ''
        install -Dm644 ${
          pkgs.writers.writeJSON "plugin.json" {
            name = "rex-hooks";
            description = "Rex terminal context";
          }
        } $out/.claude-plugin/plugin.json
        install -Dm644 ${rex}/claude.json $out/hooks/hooks.json
      '';

      # ── 受管 Run 的启动说明（格式见 ../harness.nix）─────────────────────────────────────────────
      # Role 经启动参数叠加到用户日常的 ~/.claude 上，命令用 PATH 里的 claude，与日常使用是同一个。
      # 实测（2026-12-10，Claude Code 2.1.337）：
      #   - --settings 与用户级、项目级 settings 的列表项是合并，不是覆盖：deny 规则和 hook 三处同时生效。
      #     因此用户级的 hook 压不住。
      #   - --plugin-dir 叠加的插件里，标了 disable-model-invocation 的 skill 可以用 /infra:<名字> 触发。
      #   - 后台命令的完成通知在叠加下正常；--session-id 预定后用 --resume 加同样的叠加参数可以接回，
      #     叠加的规则、hook、插件在恢复后仍然生效。
      #   - --disallowedTools 接受多个值，会吞掉后面的位置参数，所以初始输入放在 `--` 之后。
      #   - 交互式启动在没信任过的目录会先弹确认框，默认选项是退出。
      #     Root 被信任之后，在它下面全新的 Run 目录里启动不再弹（片 1 第 3 层实测）。这个确认框只能由用户回答。
      #   - 交互式启动时 `--` 之后的初始输入照常作为第一条消息；--append-system-prompt-file 的 Role 说明生效，
      #     只读的 Run 在沙箱里执行 `infra agent report` 能写进自己的 Run 目录。
      #
      # 只读 Role（定义见 ../../automation/automation.nix 的「权限」一节）在 Claude 上的做法：叠加 sandbox，
      # 并用 --disallowedTools 去掉 Edit / Write / NotebookEdit（沙箱只管 Bash 及其子进程）。
      # 实测（2026-12-10，dgx0020，Claude Code 2.1.337，bubblewrap 0.13.1）：
      #   - 启动目录设为 Run 目录时，Bash 写 Run 目录成功，写 Root 其它位置、上一级目录、Root 之外都报
      #     Read-only file system；Root 的 CLAUDE.md 仍被向上找到并加载；`git -C <Root> log / status / diff`
      #     正常。Workdir 子目录里的规则文件不会自动加载。
      #   - 不能反过来「denyWrite 整个 Root，再 allowWrite 其中的子目录」：禁止优先，子目录同样写不进去。
      #   - 沙箱还始终放开 Claude 自己的每用户临时目录（/tmp/claude-<uid>/）。框架不使用这个目录；
      #     它只意味着 Root 建在那下面时只读不成立。
      #   - excludedCommands 按绝对路径填写回报程序没有生效，匹配写法未查清。
      readOnly = {
        sandbox = {
          enabled = true;
          failIfUnavailable = true;
          allowUnsandboxedCommands = false;
        };
      };

      # Run 停下来等用户时写下标记（约定见 ../harness.nix 的 aor.agent.attention）。
      # 文档事实（code.claude.com/docs/en/hooks，2026-12）：Notification 的 permission_prompt 在确认框等了
      # 约 6 秒之后才触发，正好排除一闪而过的确认；StopFailure 在一轮因 API 错误结束时触发（rate_limit、
      # billing_error、authentication_failed、server_error 等），不分类型一律上报。hook 不在 Bash 的沙箱里
      # 运行，继承 claude 进程的环境。用户在确认框里选了拒绝之后触发哪个事件，文档没有写：这时标记留到
      # 下一次工具调用、下一条输入或回报才清掉。
      # 实测（2026-12-11，Claude Code 2.1.337）：只读的 Run 在手动权限模式下用 WebFetch，确认框出现后标记
      # 写下，Main Run 的 wait 随即返回；用户选了允许，工具执行完标记清掉；紧接着的下一个确认框再次写下标记。
      # StopFailure 和「选了拒绝」这两种情况没有实测到。
      # 沙箱在只读 Run 执行命令期间，会在启动目录的上一级（各 Run 目录所在的那一层）放占位的 .mcp.json 和
      # .claude/，命令结束后删掉：枚举 Run 目录的程序不能把它们当成 Run。
      attention = reason: [
        {
          hooks = [
            {
              type = "command";
              command = "${config.aor.agent.attention} ${reason}";
              timeout = 5;
            }
          ];
        }
      ];
      attentionHooks = lib.optionalAttrs (config.aor.agent.attention != null) {
        hooks = {
          Notification = map (h: h // { matcher = "permission_prompt"; }) (attention "permission");
          StopFailure = attention "failure";
          PostToolUse = attention "clear";
          PostToolUseFailure = attention "clear";
          UserPromptSubmit = attention "clear";
        };
      };

      # Role 的 subagents = false：去掉 Agent 和 Workflow 两个工具（2.1.337 里的名字）。只按参数渲染过，
      # 没有在真实会话里确认过模型确实看不到它们；目前也没有 Role 用到。
      delegating = ''

        用 Claude 的后台命令执行 `infra agent wait <Run 编号>`。等待期间可以继续与用户对话，
        收到后台命令完成通知后用 show 核对结果。
      '';
      roleLauncher = pkgs.writers.writePython3Bin "claude-role" {
        flakeIgnore = [ "E501" ];
      } (builtins.readFile ./role-launch.py);
      renderRole =
        name: role:
        let
          read = role.access == "read";
          denied =
            lib.optionals read [
              "Edit"
              "Write"
              "NotebookEdit"
            ]
            ++ lib.optionals (!role.subagents) [
              "Agent"
              "Workflow"
            ];
          settings = pkgs.writers.writeJSON "claude-role-${name}-settings.json" (
            { autoMemoryEnabled = false; } // lib.optionalAttrs read readOnly // attentionHooks
          );
          prompt = pkgs.writeText "claude-role-${name}.md" (
            role.context + lib.optionalString (role.delegates != [ ]) delegating
          );
        in
        {
          inherit (role) access delegates;
          commandPrefix = [ (lib.getExe roleLauncher) ];
          cwd = if read then "run_dir" else "workdir";
          argv = [
            "claude"
            "--disable-slash-commands"
            "--strict-mcp-config"
            "--settings"
            "${settings}"
            "--append-system-prompt-file"
            "${prompt}"
          ]
          # auto 也显式写出，不靠默认：全新启动时 Claude 自己就进 auto mode，但会话里记下的是 default，
          # --resume 按记录恢复，接回的 Run 就停在 manual mode、每条命令都弹确认框
          # （实测 2026-12-14，Claude Code 2.1.337；带上这个参数接回就是 auto）。
          ++ [
            "--permission-mode"
            (if role.approval == "ask" then "manual" else "auto")
          ]
          ++ lib.optionals (denied != [ ]) ([ "--disallowedTools" ] ++ denied)
          ++ [
            "--"
            "{prompt}"
          ];
        };

    in
    {
      aor.agent.launch.claude = {
        nested_delegation = true;
        session = {
          new = [
            "--session-id"
            "{session}"
          ];
          resume = [
            "--resume"
            "{session}"
          ];
        };
        bare.argv = [ "claude" ];
        # 账号（形态见 ../../account/account.nix）：`claude setup-token` 生成的长期 token 经这个变量按进程生效，
        # 配置目录仍是日常的 ~/.claude。「登录」形态（CLAUDE_CONFIG_DIR 指向账号目录）没有实测，暂不声明。
        account.secretEnv = "CLAUDE_CODE_OAUTH_TOKEN";
        roles = lib.mapAttrs renderRole config.aor.agent.roles;
      };

      programs.claude-code = {
        enable = true;
        package = inputs.llm-agents.packages.${system}.claude-code;
        # 来源见 ../../skill/，各 harness 装的是同一份。
        skills = config.aor.agent.skills;
        plugins.program-status = programStatusPlugin;
        plugins.rex-hooks = lib.mkIf (rex != null) rexPlugin;
        # 表与包装脚本见 ../../mcp/mcp.nix。home-manager 把它们放进自己生成的 personal plugin（.mcp.json），
        # 不碰手工维护的 ~/.claude.json；表为空时不生成这个插件。每项只有一条命令：参数与环境变量都在包装脚本里。
        mcpServers = lib.mapAttrs (_: server: { command = server.wrapper; }) config.aor.agent.mcp;
      };
    };
}
