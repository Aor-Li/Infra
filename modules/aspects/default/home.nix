# home-manager 侧的公共基线：给每个 HM 用户提供 config.lib.{owner,entity,repo}，并落实实体
# 声明的 home 目录。
#
# 两个来源同一份逻辑：host 内嵌的 HM 用户读 user 实体，standalone home（den.homes）
# 读 home 实体，选项定义见 meta/schema/identity.nix。
#
# config.lib.owner —— { fullname; email; }，git 等需要「我是谁」的地方从这里读。
#
# config.lib.entity —— { kind; name; }，产出这份 home 的配置是谁：kind 取 "os" / "darwin" /
# "home"（对应 nixosConfigurations / darwinConfigurations / homeConfigurations），name 是它在
# 该输出下的属性名。需要「按名字指回自己这份配置」的地方（nh）从这里读。
#
# home 目录 —— den 的 define-user battery 把它写死成平台约定（home.homeDirectory 与系统侧的
# users.users.<用户名>.home 都是普通优先级的定义），所以实体声明了 homeDirectory 时两处都用
# mkForce 覆盖，未声明时不产生任何定义。系统侧那一条经 host schema 的 user-aspects battery
# 送达 host。
#
# config.lib.repo —— 所有「链回仓库工作区」的 out-of-store symlink 都从这里出发，
# 仓库路径（repoRoot，默认 <托管仓根目录>/Infra）与模块在仓库里的相对位置都不用手写：
#
#   xdg.configFile."lazyvim".source = config.lib.repo.link ./_lazyvim;
#
# `link` 接受模块文件旁边的相对路径（求值时已是 /nix/store/<self>/modules/… 的 store 路径），
# 去掉 flake 自身的 store 前缀就得到仓库内相对路径，再接到 repoRoot 下。目录移动时链接
# 自动跟着走，不再需要「路径写死，移动本目录时必须同步改这里」这类注释。
#
# config.lib.repo.base 是托管仓的根目录（reposRoot，默认 ~/repos）。Infra 之外的常驻仓的路径不在
# 这里：它们由 trait/repo 登记，从 config.aor.repo.residents.<登记名>.path 读。
{ inputs, lib, ... }:
let
  base = entity: owner: {
    homeManager =
      { config, ... }:
      let
        base =
          if owner.reposRoot != null then owner.reposRoot else "${config.home.homeDirectory}/repos";
        root = if owner.repoRoot != null then owner.repoRoot else "${base}/Infra";
        relative = path: lib.removePrefix "${inputs.self}/" (toString path);
      in
      {
        home.homeDirectory = lib.mkIf (owner.homeDirectory != null) (lib.mkForce owner.homeDirectory);

        lib.owner = { inherit (owner) fullname email; };
        lib.entity = entity;
        lib.repo = {
          inherit base root;
          # 仓库内任意路径 → 指向工作区同一位置的 out-of-store symlink
          link = path: config.lib.file.mkOutOfStoreSymlink "${root}/${relative path}";
          # 仓库内路径的字符串形式（给需要路径而不是 symlink 的地方用）
          path = path: "${root}/${relative path}";
        };
      };
  };
in
{
  den.schema.user.includes = [
    (
      { user, host, ... }:
      base {
        kind = if host.class == "darwin" then "darwin" else "os";
        inherit (host) name;
      } user
      // lib.optionalAttrs (user.homeDirectory != null) {
        ${host.class}.users.users.${user.userName}.home = lib.mkForce user.homeDirectory;
      }
    )
  ];
  den.schema.home.includes = [
    (
      { home, ... }:
      base {
        kind = "home";
        inherit (home) name;
      } home
    )
  ];
}
