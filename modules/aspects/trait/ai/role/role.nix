# 提供：Role——与 harness 无关的职责定义，`infra agent` 按它启动 agent。
#
# 问：哪个 Role？一个 Role 一个叶子。
#
# Role 渲染成 store 里的只读产物，启动时经 harness 的启动参数叠加到用户日常的配置目录上，不为 Role 建
# 独立配置目录；怎么渲染由各 harness 自己决定（见 ../harness/）。原生 claude / codex 不注入 Role。
# 账号和模型不是 Role 的字段，是启动参数：同一个 Role 换账号不应该变成另一个 Role。
# 叠加不等于隔离：用户级 settings 的内容仍然生效，叠加的列表项是合并还是覆盖须按锁定的 CLI 版本实测。
# 否掉的做法是每个 Role 一个独立配置目录：隔离最干净，但配置目录同时装着历史、插件和登录状态，每多一个
# Role 就多一套要维护的登录，受管 Run 的行为也会和日常使用逐渐分叉。
# 术语与其余取舍见 ../automation/automation.nix。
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
      { config, lib, ... }:
      {
        config.assertions = lib.mapAttrsToList (name: role: {
          assertion = role.access != "read" || role.delegates == [ ];
          message = "Role ${name} 是只读的，delegates 必须为空。";
        }) config.aor.agent.roles;

        options.aor.agent.roles = lib.mkOption {
          default = { };
          description = "Role 的定义，按名字索引。由各 harness 渲染成启动说明。";
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                about = lib.mkOption {
                  type = lib.types.str;
                  description = "一句话说明这个 Role 做什么，显示给人看。";
                };
                instructions = lib.mkOption {
                  type = lib.types.lines;
                  description = "追加到系统提示的指令。保持简短：项目规范在项目仓里，方法在 skill 里。";
                };
                skills = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  description = "点名这个 Role 该用的 skill。只是提示，不负责安装。";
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
          );
        };
      };
  };
}
