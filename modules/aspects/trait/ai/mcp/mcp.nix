# 提供：装进各 harness 的 MCP server——在这里统一声明，各 harness 只把它们渲染成自己的配置。
#
# 问：哪个 MCP server？一个 server 一个叶子。
#   todoist.nix  Todoist 官方 MCP（本地版）；任务管理以 Todoist 为准的整体设计与迁移计划也写在那里
#
# 不在这里汇总 includes：server 带着凭据，发到哪些机器由 entity 显式 include 叶子决定。
# 表本身（下面的 option）则随 ../ai.nix 的 includes 总是在场：harness 无条件读它，一个 server 都没有
# include 的机器上也得能求值。被否：把 option 声明放进 ../harness/harness.nix——求值同样成立，但表和
# 包装脚本的生成就分在两个目录了。
#
# ── 表：aor.agent.mcp ─────────────────────────────────────────────────────────────────────────
#
# 仿照 ../skill/skill.nix：这一层声明一张表（按 server 名索引），叶子往里登记，harness 原样渲染，所以
# 同一个 server 在各 harness 上是同一份定义；别的 trait 以后也可以往里加，不必知道本机有哪些 harness。
# 只支持 stdio；远程（http）的 server 用到再加字段。
#
# 登记的写法（字段说明见下面各 option 的 description）：
#   aor.agent.mcp.<名字> = {
#     command = lib.getExe <包>;
#     args = [ … ];
#     env.<变量> = "<明文值>";
#     envFiles.<变量> = config.sops.secrets.<名字>.path;
#   };
#
# 凭据是 sops 解出来的文件，内容不能进 nix store，所以表里登记的是文件路径（envFiles），由包装脚本在
# 每次启动时读出、导出成环境变量再 exec。包装脚本在这一层生成（只读字段 wrapper），叶子只登记数据，
# 各 harness 拿到的就是同一条不带参数、不带环境变量的最终命令。没有凭据的 server 也一律走包装脚本：
# harness 一侧只有一种形状。
# 被否：
#   - 把 env 交给各 harness 自己的配置字段。凭据值会被写进 .mcp.json / config.toml。
#   - home-manager 的 programs.mcp（它也有 envFiles 和同样的包装）。它由各 harness 的
#     enableMcpIntegration 各自接入，「各 harness 是同一条最终命令」就不由本表保证了。
#
# harness 一侧不接管手工维护的配置文件（见 ../ai.nix 开头），渲染写在各自的叶子里：
#   Claude  ../harness/claude/claude.nix：经 programs.claude-code.mcpServers 进 home-manager 生成的
#           personal plugin（清单名 hm）的 .mcp.json，工具名是 mcp__plugin_hm_<server>__<工具>。
#   Codex   ../harness/codex/codex.nix：mcp_servers 合并进 config.toml。
# 表为空时两边都不产生任何配置。其余 harness（opencode、pi、antigravity）先不接，用到再加。
#
# WARN: Codex 的 config.toml 是「只合并、不接管」：从表里去掉一个 server 之后，它在 config.toml 里的
#   [mcp_servers.<名字>] 不会自动消失，要手工删掉。Claude 一侧随插件整体替换，没有这个问题。
# WARN: 同理，config.toml 里同名的旧条目若手工写过 env（或 env_vars、cwd），合并后仍会留下，要手工删掉：
#   合并是逐层叠加，表只能添键改键，写一张空表盖不掉旧键。args 是数组、整体替换，codex.nix 把它显式写成
#   空数组清掉了。
#
# ── 受管 Run ──────────────────────────────────────────────────────────────────────────────────
#
# 表里的 server 和 skill 一样，要由 Role 逐个点名才带，没有点名的不带；原则见 ../role/role.nix 的
# 「能力逐 Role 点名」。--bare 不带 Role，和日常会话一样带着全部 server。
# FIXME: 带 Role 的受管 Run（`infra agent`）现在用不了表里的任何 server，Role 还没有点名的办法：
#   Claude  --strict-mcp-config 不加载 personal plugin 带进来的 server，../harness/claude/role-launch.py
#           又把 hm 这个插件整个关掉，两处各自单独就挡得住。
#   Codex   ../harness/codex/managed-home.py 把 config.toml 里登记的 server 逐个 enabled=false。
#   修法是给 Role 加 mcp 字段，见 ../role/role.nix 的 TODO。
{ den, ... }:
{
  den.aspects.ai.mcp.homeManager =
    { lib, pkgs, ... }:
    let
      # 变量名会原样写进包装脚本，只收合法的 shell 变量名。
      envOf =
        elem:
        lib.types.addCheck (lib.types.attrsOf elem) (
          attrs: lib.all (name: builtins.match "[A-Za-z_][A-Za-z0-9_]*" name != null) (lib.attrNames attrs)
        );

      # 类型是字符串而不是 path：nix 的路径字面量一经插值就会把文件复制进 store。
      secretFile = lib.types.addCheck lib.types.str (
        path: lib.hasPrefix "/" path && !lib.hasPrefix builtins.storeDir path
      );

      # server 名会拼进 derivation 名，也是各 harness 配置里的键和工具名的一段。校验放在包装脚本的名字上
      # 而不是表的类型上：每个 harness 都读 wrapper，报错里能写出是哪个名字。
      wrapperName =
        name:
        assert lib.assertMsg (
          builtins.match "[A-Za-z0-9_-]+" name != null
        ) "aor.agent.mcp.${builtins.toJSON name}：server 名只能由字母、数字、_ 和 - 组成。";
        "mcp-${name}";

      server =
        { name, config, ... }:
        {
          options = {
            command = lib.mkOption {
              description = "server 的启动命令（stdio）：绝对路径，或交给 PATH 查找的命令名。";
              type = lib.types.str;
            };
            args = lib.mkOption {
              default = [ ];
              description = "启动命令的参数。";
              type = lib.types.listOf lib.types.str;
            };
            env = lib.mkOption {
              default = { };
              description = "要注入的环境变量，值是明文（会进 nix store）。";
              type = envOf lib.types.str;
            };
            envFiles = lib.mkOption {
              default = { };
              description = "凭据：变量名 → 文件的绝对路径。每次启动时读出文件内容（去掉末尾换行）作为该变量的值；读不到或内容为空就报错退出。路径不能在 nix store 里。与 env 同名时以这里为准。";
              type = envOf secretFile;
            };
            wrapper = lib.mkOption {
              readOnly = true;
              description = "包装脚本的路径：注入 env 与 envFiles 后 exec 启动命令。harness 渲染的就是它，不再带参数和环境变量。";
              type = lib.types.str;
            };
          };

          config.wrapper = toString (
            pkgs.writeShellScript (wrapperName name) (
              ''
                set -eu
              ''
              + lib.concatStrings (
                lib.mapAttrsToList (var: value: ''
                  export ${var}=${lib.escapeShellArg value}
                '') config.env
              )
              # 读文件用 bash 内建的 $(< …)：harness 启动 server 时的 PATH 不由这里决定，脚本不依赖任何外部命令。
              + lib.concatStrings (
                lib.mapAttrsToList (var: file: ''
                  ${var}=$(< ${lib.escapeShellArg file}) && [ -n "''$${var}" ] || {
                    echo ${lib.escapeShellArg "mcp ${name}: 读不到 ${var} 的凭据文件 ${file}，或内容为空"} >&2
                    exit 1
                  }
                  export ${var}
                '') config.envFiles
              )
              + ''
                exec ${lib.escapeShellArgs ([ config.command ] ++ config.args)} "$@"
              ''
            )
          );
        };
    in
    {
      options.aor.agent.mcp = lib.mkOption {
        default = { };
        description = "装进每个 harness 的 MCP server，按名字索引；设计见 trait/ai/mcp/mcp.nix。";
        type = lib.types.attrsOf (lib.types.submodule server);
      };
    };
}
