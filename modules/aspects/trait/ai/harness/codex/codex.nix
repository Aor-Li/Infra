# 关掉它你会失去：Codex CLI 本体、ACP 接入、桌面客户端、skill 的安装（来源见 ../../skill/）、终端里子 agent 与长命令的运行指示、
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
      #   - Playbook 插件：没有 --plugin-dir 那样的参数，但插件的开关是配置项，可以用 -c 按次打开。插件常驻
      #     安装、在 config.toml 里关着，只有带委派权的 Run 启动时打开（下面的 playbookPlugin）。
      #   - 沙箱：Main Run 沿用用户日常的沙箱和审查，`infra agent` 的委派动作在里面跑不了，靠一份放行规则
      #     让它们在沙箱之外运行（下面的 runRules）。
      #   - 写 Role 用 --add-dir 放行 Run 的材料目录。dgx0020 的 Codex 0.174.0 在新仓默认 read-only，
      #     会在进入对话前拒绝该参数。在 Codex 界面确认信任临时仓后，原生程序在同一目录的权限诊断显示
      #     workspace-write。接受 Claude 的项目信任提示不会替 Codex 记录信任。现场与回报结果见 5b 分片表。
      #   - 没有后台命令的完成通知：命令没跑完时工具先返回，之后要模型自己再去等它的输出；一轮结束之后没有
      #     东西能把它叫醒。所以 Main Run 的 wait 在前台等（下面的 delegating）。
      #   - 只读：workspace-write 沙箱默认放开启动目录、/tmp、$TMPDIR 和用户配置里的 writable_roots，后三样用 -c
      #     关掉，只剩启动目录（即 Run 目录）。内置的 apply_patch 同样受这个沙箱约束。探测结果：写 Run 目录成功，
      #     写 Root 其它位置和 Root 之外报 Read-only file system，`infra` 可以执行，网络不通。
      #   - 停下来等用户：PermissionRequest 在需要批准的那一刻触发，用户配置了自动审查时它也触发，随后多半被
      #     自动放行，所以配一个宽限期（attention_grace）；PostToolUse 和 UserPromptSubmit 清标记。
      #     一轮因 API 错误结束时没有对应的事件（Stop 只在正常结束时触发），failure 没有接。
      # hook 以插件的形式常驻（下面的 managed-run），不是受管 Run 时立刻退出。hook 要先信任才会跑：信任记的是
      # 「定义所在的路径 + 命令」，所以命令用 home 下固定的路径，换代之后不用重新审；每个账号目录看到的插件路径
      # 不同，要各审一次（Codex 里 /hooks）。
      # standalone home 可以在多个节点激活，实际主机名在激活和调用时取。
      runHookPath = ''${lib.escapeShellArg config.aor.agent.stateDir}/host/"$(uname -n)"/codex-run-hook'';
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

      # ── Playbook 插件 ───────────────────────────────────────────────────────────────────────────
      # 和 Claude 的同名：插件叫 infra，skill 在 Codex 里的名字是 infra:<名字>，用户输入 `$` 从列表里选它来触发
      # （列表里显示成「feature (infra)」，选中后输入框里是 `$infra:feature`）。
      # 不经列表、手敲 `$infra:feature` 能不能被认出来没有验证：tui/src/mention_codec.rs 里点名的名字不含冒号。
      # 探测（2026-12-11，Codex 0.174.0，临时的 CODEX_HOME 加 `codex debug prompt-input`，不调用模型）：
      #   - config.toml 里 enabled = false 时 skill 不出现；启动时加 `-c plugins.infra@infra.enabled=true` 后出现。
      #     -c 的路径按句点切分、不认引号（`plugins."infra@infra".enabled` 不生效），所以插件和 marketplace 的
      #     名字里不能有句点。
      #   - Playbook 只由用户触发：每个 skill 配一份 agents/openai.yaml 关掉隐式调用，它就不进模型看到的
      #     skill 清单。SKILL.md 开头的 disable-model-invocation 是 Claude 的写法，Codex 不认但也不报错。
      # 第 3 层验收（2026-12-14，真实会话）：受管的 Main Run 的列表里有它，日常会话里没有；选中并提交后 skill
      # 正文作为一条 <skill> 消息注入；resume 之后仍在。
      playbookPluginId = "infra@${marketplaceName}";
      hasPlaybooks = managed && config.aor.agent.playbooks != null;
      playbookPlugin = pkgs.runCommand "codex-plugin-infra" { } ''
        install -Dm644 ${
          pkgs.writers.writeJSON "plugin.json" {
            name = "infra";
            version = "0.1.0";
            description = "Playbooks for managed Runs, picked by the user as $infra:<name>";
          }
        } $out/.codex-plugin/plugin.json
        cp -r ${config.aor.agent.playbooks} $out/skills
        chmod -R u+w $out/skills
        for skill in $out/skills/*/; do
          install -Dm644 ${
            pkgs.writers.writeYAML "openai.yaml" { policy.allow_implicit_invocation = false; }
          } "$skill/agents/openai.yaml"
        done
      '';

      # ── 放行规则 ────────────────────────────────────────────────────────────────────────────────
      # 探测（2026-12-11，`codex sandbox`，workspace-write）：本机状态目录和 Root 的 .git 只读，Rex 的 socket
      # 连不上（operation not permitted），nix 的数据库打不开——begin / spawn / send / close 等都做不成。
      # 命中 allow 规则的命令不问用户、在沙箱之外运行（core/src/exec_policy.rs：每一段命令都命中才绕过）。
      # 放行的是 Main Run 的动作和谁都能用的查看动作（分组见 trait/cli/agent/agent.nix）：只限用户的动作不放，
      # report 也不放——Delegated Run 的回报本来就该在它的沙箱里完成。规则对所有 Codex 会话生效，
      # 不只是受管 Run：调用者是谁由程序自己判断，不是受管 Run 时这些动作会拒绝或只读。
      # 第 3 层验收（2026-12-14）：begin、spawn、wait、show、close、finish 都没有弹批准、没有因为沙箱失败。模型
      # 仍然给这些命令带上了 require_escalated，命中规则后直接放行，不经自动审查。
      # 规则只从各层配置目录的 rules/ 读，没有按次给的办法；而且只认真文件（DirEntry::file_type，不跟随
      # 符号链接），所以和插件一样在激活时复制进去。带重定向、`$( )`、环境变量前缀、通配符的命令不参与
      # 规则匹配，会退回到普通的请求批准。
      runRules = pkgs.writeText "infra-agent.rules" ''
        prefix_rule(
            pattern = ["infra", "agent", ["begin", "finish", "spawn", "wait", "send", "close", "show", "list", "accounts"]],
            decision = "allow",
            justification = "infra agent actions of a managed Main Run: they write the per-user state directory and talk to the Rex socket",
        )
      '';

      # 有委派权的 Role 在 Codex 上要多知道的事。Role 和 Playbook 的正文与 harness 无关，按 Claude 的能力写了
      # 「后台命令」和 /infra:<名字>；这里说明它们在 Codex 上对应什么。
      delegating = ''

        你运行在 Codex 上，下面几条优先于前文和 Playbook 里的相应说法：
        - Playbook 是 infra 插件里的 skill，名字是 infra:<名字>，正文里写的 /infra:<名字> 指的就是它。
          只在用户点名时才按 Playbook 做。
        - 这里没有后台命令的完成通知。凡是说「用后台命令执行 `infra agent wait`」的地方，改为直接执行并等到它
          返回：命令还在运行就继续等它的输出，不要结束这一轮；需要中途向用户交代时加 `--timeout <秒>`，
          超时后先交代，再接着 wait。
        - `infra agent` 的委派动作必须在沙箱之外运行，已有规则放行。每次单独写成一条简单命令：不带管道、
          重定向、`$( )`、环境变量前缀和通配符，票据放在一对单引号里作为一个参数——否则规则匹配不上，
          命令会在沙箱里失败。
      '';

      # Role 的 subagents = false 在 Codex 上只能写进说明，去不掉工具。探测（2026-12-14，Codex 0.174.0，临时的
      # CODEX_HOME 加 `codex debug prompt-input`，不调用模型）：collaboration 这组工具（spawn_agent 等）在
      # `-c features.multi_agent=false`、multi_agent_v2、collab、collaboration_modes 各种取值下都还在；
      # agents.max_depth=0 被接受但工具不变；agents.max_threads=0 报错（至少是 1）。
      noSubagents = ''

        不要使用内置的子 agent：collaboration 这组工具（spawn_agent 等）一律不调用，所有工作在本对话里完成。
      '';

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
            ''
            + lib.optionalString (role.delegates != [ ]) delegating
            + lib.optionalString (!role.subagents) noSubagents;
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
          ++ lib.optionals (!read) [ "--add-dir" "{run_dir}" ]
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
      plugins = [
        {
          name = "managed-run";
          source = managedRunPlugin;
        }
        {
          name = "program-status";
          source = programStatusPlugin;
        }
      ]
      ++ lib.optional hasPlaybooks {
        name = "infra";
        source = playbookPlugin;
      };
      marketplace = pkgs.runCommand "codex-marketplace-${marketplaceName}" { } ''
        mkdir -p $out/plugins
        ${lib.concatMapStrings (plugin: ''
          cp -r ${plugin.source} $out/plugins/${plugin.name}
        '') plugins}
        install -Dm644 ${
          pkgs.writers.writeJSON "marketplace.json" {
            name = marketplaceName;
            interface.displayName = "Infra";
            plugins = map (plugin: {
              inherit (plugin) name;
              source = {
                source = "local";
                path = "./plugins/${plugin.name}";
              };
              policy = {
                installation = "INSTALLED_BY_DEFAULT";
                authentication = "ON_INSTALL";
              };
              category = "Productivity";
            }) plugins;
          }
        } $out/.agents/plugins/marketplace.json
      '';
    in
    {
      programs.codex = {
        enable = true;
        package = inputs.llm-agents.packages.${system}.codex;
        # 来源见 ../../skill/，各 harness 装的是同一份。
        skills = config.aor.agent.skills;
        marketplaces.${marketplaceName} = marketplace;
        settings = {
          features.plugin_hooks = true;
          plugins = {
            "program-status@${marketplaceName}".enabled = true;
            "managed-run@${marketplaceName}".enabled = managed;
          }
          # 关着装：只有带委派权的受管 Run 在启动时按次打开（见上面的 playbookPlugin）。
          // lib.optionalAttrs hasPlaybooks { ${playbookPluginId}.enabled = false; };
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
        plugin = lib.optionals hasPlaybooks [
          "-c"
          "plugins.${playbookPluginId}.enabled=true"
        ];
        # 账号（形态见 ../../account/account.nix）：ChatGPT 登录会轮换并写回 auth.json，只能是「登录」形态，
        # 靠 CODEX_HOME 指向账号目录按进程生效。共用的是配置类条目（Codex 写 config.toml 时跟随符号链接写到
        # 目标上）；会话材料、历史和缓存留在账号目录；集群共享账号目录时，SQLite 留在节点本地。
        account = {
          home = {
            env = "CODEX_HOME";
            # 0.174.0 的 app-server 在这个目录建立 state、logs、goals、memories 和 queue 的 WAL。
            sharedEnv.CODEX_SQLITE_HOME = "{local_state}";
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

      home.activation.codexRunHook = lib.hm.dag.entryAfter [ "agentStateMove" "linkGeneration" ] ''
        hook=${runHookPath}
        run mkdir -p "$(dirname "$hook")"
        if [ ! -L "$hook" ]; then
          warnEcho "受管 Run：Codex hook 入口改到 $hook。请在各账号的 /hooks 中审核 managed-run。"
        fi
        run ln -sfn ${lib.getExe runHook} "$hook"
      '';

      # 插件要以真文件的形式放进 Codex 的安装布局，不能用 home.file 链接过去（0.174.0 源码，实测 2026-12-11）：
      #   - 找已安装的版本时不跟随符号链接（core-plugin-common/src/installed.rs 用 DirEntry::file_type），
      #     版本目录是链接等于没装；
      #   - 清单 plugin.json 是符号链接时被拒绝（utils/plugins/src/plugin_namespace.rs）。
      # 两种情况都不报错，表现为插件的 hook 不出现在 /hooks 里、也不执行。所以每次激活时复制一份。
      home.activation.codexInfraPlugins = lib.hm.dag.entryAfter [ "linkGeneration" ] (
        lib.concatMapStrings (plugin: ''
          run rm -rf "$HOME/.codex/plugins/cache/${marketplaceName}/${plugin.name}/local"
          run mkdir -p "$HOME/.codex/plugins/cache/${marketplaceName}/${plugin.name}"
          run cp -rL --no-preserve=mode ${plugin.source} "$HOME/.codex/plugins/cache/${marketplaceName}/${plugin.name}/local"
        '') plugins
        # 放行规则同样要是真文件（见上面的 runRules）。
        + lib.optionalString managed ''
          run mkdir -p "$HOME/.codex/rules"
          run install -m644 ${runRules} "$HOME/.codex/rules/infra-agent.rules"
        ''
      );

      # ACP adapter 当前主要供 Obsidian 的 Agent 插件启动 Codex。
      home.packages = [ inputs.llm-agents.packages.${system}.codex-acp ];
    };
}
