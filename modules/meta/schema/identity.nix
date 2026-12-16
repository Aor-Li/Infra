# 「这份 home 属于谁、home 目录在哪、仓库 checkout 在哪」。
#
# 同一组选项同时挂在 user 与 home 两种实体上：nixos / darwin 主机上的用户由 host
# 内嵌的 home-manager 模块产出（读 user），没有对应 host 的 standalone home（如
# aor@turbo-ai）读 home。HM 侧统一经由 config.lib.{owner,repo} 取值（见
# aspects/default/home.nix），trait 不用关心自己落在哪条 pipeline 里。
#
# fullname / email 的默认值是个人身份，实体声明里只有不一样的才写：host 上的用户写在
# users.<name> 里，standalone home 写在 home 上。
{ lib, ... }:
let
  options = {
    fullname = lib.mkOption {
      type = lib.types.str;
      default = "Aor-Li";
      description = "Full name of the home's owner (used as git user.name).";
    };

    email = lib.mkOption {
      type = lib.types.str;
      default = "liyifeng0039@gmail.com";
      description = "Email of the home's owner (used as git user.email).";
    };

    # home 目录的绝对路径。null = 平台约定（Linux /home/<用户名>，darwin /Users/<用户名>），
    # 这个约定由 den 的 define-user battery 写死、不带优先级；例外的机器在实体声明里写这个值，
    # 覆盖的实现见 aspects/default/home.nix。
    #
    # 值必须在求值期确定，所以由实体声明，而不是求值时读 $HOME（那需要 --impure，同一个
    # 版本在不同机器上求值结果不同）。同一份 standalone 配置对应的节点若 home 目录不同，
    # 拆成不同实体。
    homeDirectory = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Absolute path of the home directory; null means the platform convention.";
    };

    # 托管仓的根目录（术语见 aspects/trait/repo/repo.nix）。null = <home>/repos。所有托管仓默认在
    # <根目录>/<登记名>/，这台机器想整体换地方就改这个值。
    reposRoot = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Absolute path of the directory holding managed repositories; null means <home>/repos.";
    };

    # 本仓库在这台机器上 checkout 到哪。null = <托管仓根目录>/Infra。只有 Infra 不跟其他托管仓放在
    # 一起时才写。所有 out-of-store symlink 都经由 config.lib.repo 从这里出发，仓库换位置只改这一个值。
    #
    # 它留在 schema 而不是 trait/repo：nix/tool/nh 等低层 trait 也要知道 Infra 在哪，而它们在依赖链上
    # 位于 repo 之下。trait/repo/infra.nix 把这个事实登记进常驻仓的表，不另外定义。
    repoRoot = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Absolute path of this repository's checkout on the machine; null means <reposRoot>/Infra.";
    };
  };
in
{
  den.schema.user.options = options;
  den.schema.home.options = options;
}
