# 提供：`infra` 命令——本仓定制能力的统一命令行入口。
#
# 问：`infra` 的哪个领域？一个领域一个目录。
#
# 人和 agent 共用 `infra` 这个公开入口。人直接运行命令，agent 按需读取 skill 后通过
# Shell 工具运行同一条命令。这样换 harness 时仍能复用命令和脚本，也能在终端复现 agent 的操作。
# 只有调用方没有 Shell、需要只授权特定操作等明确需求时，才为 Infra 能力增加专用工具
# （如 MCP tool），复用同一套实现。配套 skill 的归属见 ../ai/skill/skill.nix。
#
# 新增或调整命令时遵循以下原则：
#   每个动作通过 `--help` 说明用法和参数；查询动作提供 `--json`，让脚本和 agent 免于解析展示文本。
#   尽量能从任意目录运行。配置和状态由实现定位，调用者无需先进入某个固定工作目录。
#   项目级动作可以用当前目录识别目标项目。
#
# 领域（domain）：`infra` 的第一级，面向使用者的分类，回答「我想做哪方面的事」。它不从 aspect 路径
#   推导：trait 树按能力的目的归属，领域按用途归类，命令名因此不随目录整理而变。
# 动作（action）：`infra` 的第二级，一个动词。命令固定两级 `infra <领域> <动作> [参数…]`，
#   不设第三级；动作之后的参数原样交给它背后的程序。
# 控制接口（control interface）：能力 trait 为了被控制而公开的一组有类型的值（路径、名字、
#   可执行文件），放在 home-manager 选项 `aor.control.<能力>` 下，由本目录在构建命令时读取。
# 可用条件：领域在本机能否使用，由领域自己声明（`unavailable`）。依赖的能力不在、或缺必要的
#   配置时，领域仍然列在帮助里，标为「本机不可用」并说明原因；各机器上 `infra` 的形状因此相同。
#
# 哪些命令进 `infra`（两条都满足）：
#   1. 能力是本仓实现的。上游工具、只给上游程序套一层环境变量的启动器（nvim-lazy）不算。
#   2. 由人或 agent 当作入口主动调用。被别的程序按固定名字或路径调用的胶水（ssh 的 ProxyCommand、
#      BROWSER、harness 的 hook、编辑器按上游名字找的 wrapper）不算——它们的名字是调用方的契约。
#
# 能力与控制的分界：让能力成立的动作留在能力 trait（clash 的配置收敛、Env 的绑定），没有 `infra`
# 的机器也必须能完成它们，这里只用一行动作转调；在能力之上查看、选择、调优的动作在这里实现。
# 不依赖其他 trait 的定制能力（hardware）直接整个住在这里。
#
# 为什么命令归这里，而不是留在能力 trait 里向 `infra` 注册：注册意味着 clash 这样的低层要引用
# `infra` 的选项，违反单向依赖（低层不知道高层存在）；现在只有本目录知道能力 trait。被否的另外
# 两种形态：单体 CLI 把所有实现收进一个程序，能力 trait 的构建期事实（sops 路径、settings）
# 无处传入；只做命名约定（infra-net-sel）则帮助与补全没有数据来源。
#
# 新增一个动作：在领域的 `actions` 里加一项。背后的程序认识这个动作时，两边都要写。
# 新增一个领域：
#   1. 建 `<领域>/<领域>.nix`，声明 `den.aspects.cli.<领域>`，在 homeManager class 里设置
#      `aor.cli.domains.<领域>`；背后的程序用 store 路径引用，不放进 home.packages。
#   2. 加进下面的 includes。
#   3. 依赖某个能力时，让那个能力 trait 公开 `aor.control.<能力>`（类型 nullOr，默认 null），
#      这里读到 null 就填 `unavailable`。不要在这里用 `host` 的属性或平台判断来猜能力在不在。
{ den, ... }:
{
  den.aspects.cli = {
    includes = [
      den.aspects.cli.hardware
      den.aspects.cli.net
      den.aspects.cli.env
      den.aspects.cli.repo
      den.aspects.cli.agent
      den.aspects.cli.entity
      den.aspects.cli.service
    ];

    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        domains = config.aor.cli.domains;
        names = lib.attrNames domains;
        usable = lib.filterAttrs (_: d: d.unavailable == null) domains;
        unusable = lib.filterAttrs (_: d: d.unavailable != null) domains;

        # 名字都是 ASCII，按字符数补空格即可对齐
        pad = width: s: s + lib.strings.replicate (lib.max 0 (width - lib.stringLength s)) " ";
        widest = xs: lib.foldl' lib.max 0 (map lib.stringLength xs);
        rows =
          items:
          lib.concatMapStringsSep "\n" (
            it: "  ${pad (widest (map (i: i.name) items)) it.name}  ${it.about}"
          ) items;

        topHelp = ''
          infra：Nix Infra 配置仓提供的命令行工具

          用法：infra <领域> <动作> [参数…]
                infra <领域> --help
        ''
        + lib.optionalString (usable != { }) ''

          领域：
          ${rows (
            lib.mapAttrsToList (name: d: {
              inherit name;
              inherit (d) about;
            }) usable
          )}
        ''
        + lib.optionalString (unusable != { }) ''

          本机不可用：
          ${rows (
            lib.mapAttrsToList (name: d: {
              inherit name;
              about = "${d.about}（${d.unavailable}）";
            }) unusable
          )}
        '';

        domainHelp = name: d: ''
          infra ${name}：${d.about}

          用法：infra ${name} <动作> [参数…]

          动作：
          ${rows d.actions}
        '';

        # 帮助文字走带引号的 heredoc，内容不会被 shell 展开
        heredoc = text: ''
          cat <<'INFRA_HELP'
          ${lib.removeSuffix "\n" text}
          INFRA_HELP
        '';

        domainCase =
          name: d:
          if d.unavailable != null then
            ''
              ${name})
                echo "infra ${name}：本机不可用——"${lib.escapeShellArg d.unavailable} >&2
                exit 1
                ;;
            ''
          else
            ''
              ${name})
                shift
                case "''${1:-}" in
                  "" | -h | --help | help)
                    ${heredoc (domainHelp name d)}
                    ;;
                ${lib.concatMapStrings (a: ''
                  ${a.name})
                    shift
                    ${lib.optionalString (a.execOnFlag != null) ''
                      for arg in "$@"; do
                        case "$arg" in
                          --) break ;;
                          ${lib.escapeShellArg a.execOnFlag}) exec ${lib.escapeShellArgs a.run} "$@" ;;
                        esac
                      done
                    ''}
                    ${lib.optionalString (!a.stay) "exec "}${lib.escapeShellArgs a.run} "$@"
                    ;;
                '') d.actions}
                  *)
                    echo "infra ${name}：未知动作 $1，见 infra ${name} --help" >&2
                    exit 2
                    ;;
                esac
                ;;
            '';

        infra = pkgs.writeShellApplication {
          name = "infra";
          text = ''
            case "''${1:-}" in
              "" | -h | --help | help)
                ${heredoc topHelp}
                ;;
            ${lib.concatStrings (lib.mapAttrsToList domainCase domains)}
              *)
                echo "infra：未知领域 $1，见 infra --help" >&2
                exit 2
                ;;
            esac
          '';
        };

        # fish 补全：每条规则自带 -f，只在补领域 / 动作的位置关掉文件补全；动作之后回到默认的文件补全，
        # 除非动作给了固定的候选（complete）。
        fishComplete =
          cond: name: about:
          "complete -c infra -f -n ${lib.escapeShellArg cond} -a ${lib.escapeShellArg name} -d ${lib.escapeShellArg about}";
        seen = xs: "__fish_seen_subcommand_from ${lib.concatStringsSep " " xs}";
        fishDomain =
          name: d:
          [
            (fishComplete "not ${seen names}" name (
              if d.unavailable == null then d.about else "本机不可用：${d.unavailable}"
            ))
          ]
          ++ lib.optionals (d.unavailable == null) (
            let
              actionNames = map (a: a.name) d.actions;
            in
            map (a: fishComplete "${seen [ name ]}; and not ${seen actionNames}" a.name a.about) d.actions
            ++ lib.concatMap (
              a:
              map (
                cand:
                "complete -c infra -f -n ${lib.escapeShellArg "${seen [ name ]}; and ${seen [ a.name ]}"} -a ${lib.escapeShellArg cand}"
              ) a.complete
            ) d.actions
          );
      in
      {
        options.aor.cli.domains = lib.mkOption {
          default = { };
          description = "`infra` 的领域表，由 trait/cli/<领域>/ 各自填写；术语见 trait/cli/cli.nix。";
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                about = lib.mkOption {
                  type = lib.types.str;
                  description = "一句话说明，显示在 `infra --help`。";
                };
                unavailable = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  description = "本机不可用的原因；null 表示可用。";
                };
                actions = lib.mkOption {
                  default = [ ];
                  description = "动作表，顺序即帮助里的展示顺序。";
                  type = lib.types.listOf (
                    lib.types.submodule {
                      options = {
                        name = lib.mkOption { type = lib.types.str; };
                        about = lib.mkOption {
                          type = lib.types.str;
                          description = "一句话说明，显示在 `infra <领域> --help`。";
                        };
                        run = lib.mkOption {
                          type = lib.types.listOf lib.types.str;
                          description = "要执行的命令行（可执行文件的 store 路径 + 固定参数）；用户给的参数接在后面。";
                        };
                        execOnFlag = lib.mkOption {
                          type = lib.types.nullOr lib.types.str;
                          default = null;
                          description = "stay 动作在 -- 之前遇到此开关时直接 exec，让原生程序接管终端。";
                        };
                        stay = lib.mkOption {
                          type = lib.types.bool;
                          default = false;
                          description = "不把 `infra` 进程换成这条命令，而是留在原地当它的父进程。给需要让终端认出「这是 infra 启动的程序」的动作用（见 trait/cli/agent/agent.nix）。";
                        };
                        complete = lib.mkOption {
                          type = lib.types.listOf lib.types.str;
                          default = [ ];
                          description = "动作之后第一个参数的固定候选（如 Project 名），用于补全。";
                        };
                      };
                    }
                  );
                };
              };
            }
          );
        };

        config = {
          home.packages = [ infra ];
          xdg.configFile."fish/completions/infra.fish".text = lib.concatLines (
            lib.concatLists (lib.mapAttrsToList fishDomain domains)
          );
        };
      };
  };
}
