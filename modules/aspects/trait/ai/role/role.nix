# 提供：Role——与 harness 无关的职责定义，`infra agent` 按它启动 agent。
#
# 问：哪个 Role？一个 Role 一个叶子。
#
# 职责、指定 skill 的完整目录和委派协议由同一个定义渲染，两种 harness 只补各自的工具用法。
# 带 Role 启动与接回时关闭日常 skill 清单、个人插件、外部连接器和自动记忆。项目指令仍由原生 harness 加载；
# 账号、登录、权限与 Run 回报沿用各自适配器。直接启动和 --bare 使用日常的 skill 与插件。
# 术语与其余取舍见 ../automation/automation.nix。
#
# ── 原生能力与拓展能力 ──────────────────────────────────────────────────────────────────────────
#
# Role 的上下文默认最小，能力按需要给。带 Role 的 Run 里有两类能力，处理方式不同：
#   原生能力  harness 有效执行所必需的内置能力（内置工具、内置子 agent 等）。--bare 和各个 Role 通用，按
#             harness 的原生默认配置运行，不逐项控制。
#   拓展能力  与具体任务场景相关、经 Infra 加进 harness 的能力（skill 和 MCP server）。Role 按自己的任务
#             场景显式引入，没有点名的一律不带；日常会话里装了什么不会顺带进来。
# 引入哪些拓展能力看 Role 的层次：orchestrator 这类高层 Role 要按用户的整体工作计划派活、把进展记回去，
# 可以带上读写计划的能力（Todoist 之类）；底层的开发与验收 Role 不带——看不到整体计划，它更专注手上的
# 局部任务。
#   skill   skills 字段点名；带 Role 启动时关闭日常 skill 清单。
#   MCP     还没有字段，所有 Role 都不带（见下面的 TODO）。
# access、subagents、delegates 管的是权限与委派，不是为了缩小上下文，不属于拓展能力。
#
# TODO: 给 Role 加 mcp 字段（和 skills 一样从 aor.agent.mcp 里点名），harness 只带点名的 server：
#   Claude  保留 --strict-mcp-config 和关 hm 插件，另用 --mcp-config 逐个写入点名 server 的包装脚本。
#           这样带进来的工具名是 mcp__<server>__<工具>，不带日常会话里的 plugin_hm_ 前缀。
#   Codex   ../harness/codex/managed-home.py 逐个 enabled=false 时跳过点名的 server。
# TODO: 定现有各 Role 的 mcp 取值：orchestrator 带 todoist，implementer、reviewer 不带，feature 未定。
{ den, ... }:
{
  den.aspects.ai.role = {
    includes = [
      den.aspects.ai.role.feature
      den.aspects.ai.role.orchestrator
      den.aspects.ai.role.implementer
      den.aspects.ai.role.reviewer
    ];

    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        skills = config.aor.agent.skills;
        protocol = config.aor.agent.delegationProtocol;
        skillFile =
          name:
          let
            src = skills.${name} or (throw "Role 引用的 skill 未登记：${name}");
            dir =
              if builtins.isPath src || lib.hasPrefix "${builtins.storeDir}/" src then
                src
              else
                pkgs.writeTextDir "SKILL.md" src;
          in
          "${dir}/SKILL.md";
      in
      {
        config.assertions = lib.mapAttrsToList (name: role: {
          assertion = role.access != "read" || role.delegates == [ ];
          message = "Role ${name} 是只读的，delegates 必须为空。";
        }) config.aor.agent.roles;

        options.aor.agent.roles = lib.mkOption {
          default = { };
          description = "Role 的定义，按名字索引。由各 harness 渲染成启动说明。";
          type = lib.types.attrsOf (
            lib.types.submodule (
              { config, ... }: {
                options = {
                  about = lib.mkOption {
                    type = lib.types.str;
                    description = "一句话说明这个 Role 做什么，显示给人看。";
                  };
                  instructions = lib.mkOption {
                    type = lib.types.lines;
                    description = "追加到系统提示的指令。保持简短：项目规范在项目仓里，方法在 skill 里。";
                  };
                  context = lib.mkOption {
                    type = lib.types.str;
                    readOnly = true;
                    default =
                      config.instructions
                      + lib.optionalString (config.skills != [ ]) (
                        "\n开始任务时先读取本 Role 的 skill，配套文件以各自 SKILL.md 的目录为准：\n"
                        + lib.concatMapStrings (name: "- ${name}：${skillFile name}\n") config.skills
                      )
                      + lib.optionalString (config.delegates != [ ]) protocol;
                    description = "所有 harness 共用的 Role 上下文。";
                  };
                  skills = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                    description = "从 aor.agent.skills 选取这个 Role 的 skill。";
                  };
                  access = lib.mkOption {
                    type = lib.types.enum [
                      "read"
                      "write"
                    ];
                    description = "对 Root 的读写级别。read 由 harness 用系统级限制强制，只留 Run 目录可写。";
                  };
                  delegates = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                    description = "可以委派给哪些 Role。空表示没有委派权。";
                  };
                  subagents = lib.mkOption {
                    type = lib.types.bool;
                    default = true;
                    description = "能不能用 harness 内置的子 agent（含内置的 Workflow 工具）。false 时由 harness 去掉这些工具；做不到的 harness 只能写进说明，见各自的 .nix。";
                  };
                  approval = lib.mkOption {
                    type = lib.types.enum [
                      "auto"
                      "ask"
                    ];
                    default = "auto";
                    description = "权限确认方式：auto 沿用用户日常的自动审查，ask 逐次询问。没有全部放行。";
                  };
                };
              }
            )
          );
        };
      };
  };
}
