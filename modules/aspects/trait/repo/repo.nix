# 关掉它你会失去：常驻仓的成员声明、路径接口、缺失检查与补齐程序——依赖 Infra / Notes 路径的工具
# 不再知道它们在哪，新机器上也没有一条命令能把它们 clone 到位。
#
# 问：哪个常驻仓？一个常驻仓一个叶子（infra / notes）。
#
# 术语
#   托管仓：由 `infra repo` 管理的仓的总称，分三种。默认都在 `<home>/repos/<登记名>/`，平铺，不按
#     种类分子目录——种类会变，写进路径就得搬目录。根目录由实体的 reposRoot 改（meta/schema/identity.nix）。
#   常驻仓：实体声明了就必须存在，nix 管理的工具按路径引用它。单个普通 checkout。本目录只管这一种。
#   开发仓：按需 clone，bare 仓加按分支的多个工作区。
#   阅读仓：按需 clone，普通 clone。
#   登记名：托管仓的名字，也是它的目录名（Infra、Notes）。
#   可写 / 只读：一个实体对一个常驻仓的权限。
#   同步由谁负责：`git`（`infra repo sync` 做快进）或「仓内自管」（`self`：仓有自己的同步纪律，
#     `infra` 只查看、不改动）。
#   补齐：把本实体声明了但缺失的常驻仓 clone 到声明位置。
#
# 成员：Infra 在基线（下面的 includes）；其余常驻仓由实体显式 include 对应的叶子。依赖某个常驻仓的
# 工具读 `config.aor.repo.residents.<登记名>`，用 `config.aor.repo.residents ? <登记名>` 判断本机
# 有没有，没有时自己声明不可用。
#
# 路径接口：`config.aor.repo.residents.<登记名>.path` 是求值期确定的绝对路径，其他 trait 从这里读，
# 不自己拼。Infra 是例外中的源头：nix/tool/nh 在依赖链上位于本目录之下，所以「Infra 在哪」由基线与
# schema 提供（`config.lib.repo`，见 aspects/default/home.nix），infra.nix 把它登记进同一张表。
#
# clone 不在 switch 里做：activation 只做不联网的缺失检查并提示命令，clone 由补齐程序完成。让
# activation 自动 clone 会使 switch 依赖网络和凭据，被否。没有任何后台或自动的同步动作。
#
# 补齐程序 repo-ensure 不在 PATH 上：人的入口是 `infra repo ensure`（trait/cli/repo 转调）。它是让
# 「常驻仓存在」成立的动作，所以实现留在这里；查看与同步在 trait/cli/repo。两边共用的事实经控制接口
# `aor.control.repo` 传过去（术语见 trait/cli/cli.nix）。
{ den, ... }:
{
  den.aspects.repo = {
    includes = [ den.aspects.repo.infra ];

    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        base = config.lib.repo.base;

        resident = lib.types.submodule (
          { name, config, ... }:
          {
            options = {
              name = lib.mkOption {
                type = lib.types.str;
                default = name;
                description = "登记名，也是默认的目录名。";
              };
              path = lib.mkOption {
                type = lib.types.str;
                default = "${base}/${config.name}";
                description = "checkout 的绝对路径。";
              };
              url = lib.mkOption {
                type = lib.types.str;
                description = "远端地址，标准写法；用哪把钥匙不写进地址（见 keyFile）。";
              };
              access = lib.mkOption {
                type = lib.types.enum [
                  "rw"
                  "ro"
                ];
                description = "本实体对它的权限：可写（rw）或只读（ro）。";
              };
              sync = lib.mkOption {
                type = lib.types.enum [
                  "git"
                  "self"
                ];
                description = "同步由谁负责：git = `infra repo sync` 快进；self = 仓内自管，只查看。";
              };
              keyFile = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "访问远端用的私钥路径；null = 用机器上已有的凭据。补齐时写进该仓自己的 core.sshCommand。";
              };
              legacyPath = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "统一到 <home>/repos 之前的旧位置；补齐时发现旧位置有仓就打印迁移步骤，不自动搬。";
              };
              migration = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "从旧位置迁移的步骤，逐条打印。";
              };
            };
          }
        );

        residents = lib.attrValues config.aor.repo.residents;

        ensure =
          pkgs.writers.writePython3Bin "repo-ensure"
            {
              # 排在 PATH 之后：平时用使用者自己的 git 与 ssh（与手工操作同一套凭据和 ssh 配置），
              # 只在 PATH 里没有 git 时兜底。
              makeWrapperArgs = [
                "--suffix"
                "PATH"
                ":"
                (lib.makeBinPath [ pkgs.git ])
              ];
              flakeIgnore = [ "E501" ];
            }
            (
              builtins.replaceStrings [ "@residents@" ] [ (builtins.toJSON residents) ] (
                builtins.readFile ./repo-ensure.py
              )
            );
      in
      {
        options.aor.repo.residents = lib.mkOption {
          type = lib.types.attrsOf resident;
          default = { };
          description = "本实体的常驻仓，按登记名索引；由 trait/repo/ 的各叶子填写。";
        };

        options.aor.control.repo = lib.mkOption {
          default = null;
          description = "托管仓的控制接口；null 表示本机没有托管仓能力。";
          type = lib.types.nullOr (
            lib.types.submodule {
              options = {
                base = lib.mkOption {
                  type = lib.types.str;
                  description = "托管仓的根目录。";
                };
                residents = lib.mkOption {
                  type = lib.types.listOf resident;
                  description = "本实体的常驻仓。";
                };
                ensure = lib.mkOption {
                  type = lib.types.str;
                  description = "补齐程序，无参数：clone 缺失的常驻仓，或打印迁移步骤。";
                };
              };
            }
          );
        };

        config = {
          aor.control.repo = {
            inherit base residents;
            ensure = lib.getExe ensure;
          };

          # 只看目录在不在，不联网、不失败：缺了也要让 switch 走完，补齐才有程序可用。
          home.activation.residentRepos = lib.hm.dag.entryAfter [ "writeBoundary" ] (
            lib.concatMapStrings (r: ''
              if [ ! -e ${lib.escapeShellArg "${r.path}/.git"} ]; then
                echo "常驻仓 ${r.name} 缺失：${r.path}，运行 infra repo ensure 补齐" >&2
              fi
            '') residents
          );
        };
      };
  };
}
