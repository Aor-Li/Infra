# 关掉它你会失去：nh（带 diff 的 switch、定期清理旧世代）。
#
# switch 不带参数：按产出这份 home 的配置自己的名字设置 nh 的变量，`nh os switch` /
# `nh darwin switch` / `nh home switch` 在任何机器上都不用写 flake 路径与配置名。只设本机
# 那一种对应的变量，其余两种在这台机器上没有可 switch 的配置。
#
# 变量的形式是 `<仓路径>#<配置名>`（nh 4.5.2 实测）：属性路径优先于按主机名的查找，所以配置名
# 与主机名不同的机器（aor@turbo-ai 的各节点）也能命中；路径写到配置名为止，再往下
# （如 `.activationPackage`）nh 会报 "Attribute path is too specific"。
#
# `home-manager switch` 只按 `用户@主机名`、`用户` 查找，没有变量可指定配置名，不为它做别名。
{
  den.aspects.nix.tool.nh.homeManager =
    { config, ... }:
    let
      inherit (config.lib) entity;
    in
    {
      programs.nh = {
        enable = true;
        flake = config.lib.repo.root;
        "${entity.kind}Flake" = "${config.lib.repo.root}#${entity.name}";

        clean.enable = true;
        clean.extraArgs = "--keep-since 4d --keep 3";
      };
    };
}
