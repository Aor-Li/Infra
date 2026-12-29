# 提供：agent 订阅账号的保存与切换，以及受管 Run 可以点名使用的具名账号。
#
# 问：哪个账号（或哪种账号工具）？caam 是日常手动切换默认登录的工具；其余叶子各定义一个具名账号。
#
# 账号：受管 Run 以谁的订阅运行（`infra agent run / spawn --account <名字>`）。不给账号时用 harness 日常的
# 登录，和原生 `claude`、`codex` 一样。账号按进程生效，不改默认登录，所以不同账号的 Run 可以同时存在，
# 也不依赖 caam。账号属于某一个 harness，点了账号也就定了 harness。它是启动参数，不是 Role 的字段。
#
# 三种形态，怎样落到具体 harness 上由 harness 自己声明（../harness/harness.nix 的 account）：
#   密钥    凭据是一段长期有效的文字，放在 sops 里，启动时读出来经环境变量交给 harness。只适合不会自己
#           变化的凭据（Claude 的 `claude setup-token`）。仓库里只有 sops 的引用，内容不进 store、记录和日志。
#   登录    凭据是 harness 自己维护、会轮换的登录状态（Codex 的 ChatGPT 登录），放不进 sops。每个账号有一个
#           账号目录，harness 的配置目录指向它：登录状态和会话是账号自己的，配置、规则、
#           hook、skill 链接到默认配置目录共用。共用账号目录的集群只需执行一次 `infra agent login <名字>`；它和默认登录
#           是两次独立的登录，互不顶替。不要把默认目录里的登录文件复制过来：两份共用一条轮换链，先刷新的
#           一方会让另一方失效。
#   启动器  harness 在别处运行（容器），由一条命令代替 harness 的可执行文件。本机的环境带不进去，所以不激活
#           开发环境；可以再限制只能用于 Delegated Run、只能跑某种权限的 Role。
#
# 哪些账号存在是用户的事实，定义在各叶子里；`infra agent accounts` 列出它们在本机是否可用。
{ den, ... }:
{
  den.aspects.ai.account = {
    includes = [
      den.aspects.ai.account.caam
      den.aspects.ai.account.codex
      den.aspects.ai.account.cc-claude
    ];

    homeManager =
      { lib, ... }:
      {
        options.aor.agent.accounts = lib.mkOption {
          default = { };
          description = "具名账号，按名字索引。形态见 trait/ai/account/account.nix。";
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                harness = lib.mkOption {
                  type = lib.types.str;
                  description = "这个账号属于哪个 harness。";
                };
                about = lib.mkOption {
                  type = lib.types.str;
                  description = "一句话说明，显示给人看。不写邮箱等个人信息。";
                };
                secret = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  description = "密钥形态：解密后的凭据文件路径，通常是 config.sops.secrets.<名字>.path。";
                };
                login = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                  description = "登录形态：账号有自己的账号目录，由用户登录，共享目录的节点沿用同一次登录。";
                };
                nestedDelegation = lib.mkOption {
                  type = lib.types.bool;
                  default = true;
                  description = "该账号的 Delegated Run 能否再委派。";
                };
                launcher = lib.mkOption {
                  type = lib.types.nullOr (lib.types.listOf lib.types.str);
                  default = null;
                  description = "启动器形态：代替 harness 可执行文件的命令，{cwd} 是启动目录，{commandPrefix} 在目标环境展开为启动前缀参数。";
                };
                requires = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  description = "这些路径都存在，账号在本机才可用（如容器的部署目录）。";
                };
                note = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  description = "接在 Delegated Run 初始输入后面的一句话，说明这个账号的运行环境有什么不同。";
                };
                main = lib.mkOption {
                  type = lib.types.bool;
                  default = true;
                  description = "能否用来启动 Main Run。";
                };
                access = lib.mkOption {
                  type = lib.types.nullOr (lib.types.listOf (lib.types.enum [ "read" "write" ]));
                  default = null;
                  description = "允许的 Role 权限；null 表示不限。";
                };
              };
            }
          );
        };
      };
  };
}
