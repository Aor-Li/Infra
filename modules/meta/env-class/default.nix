# Env 的输出侧：den 的第四个 class `devenv`，以及它对应的 flake 输出。
#
# class 与输出一一对应：nixos → nixosConfigurations，homeManager → homeConfigurations，
# devenv → devenvModules.<project>。能力（trait/dev/…）在 `devenv` class 下写按需的一面，
# Project（trait/env/project/…）用 includes 把它们组合起来，这里把组合结果解析成一个 devenv 模块，
# 由 devenv 命令行导入（外壳的生成与绑定见 trait/env/runtime）。
#
# devenv 求值时不在任何 entity 的 pipeline 里：`devenv` class 里不能要 `host` / `user` / `settings`。
# `{ host, ... }:` 形式的内容会被 den 静默丢弃，`{ settings, ... }:` 会直接报错。
{
  config,
  den,
  lib,
  ...
}:
{
  options.env.projects = lib.mkOption {
    default = { };
    description = "Project 的注册表：名字与 den.aspects.env.project.<name> 一致。";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          nixpkgs = lib.mkOption {
            type = lib.types.str;
            description = "这个 Project 的 pkgs 取本 flake 的哪个 input；版本因此只锁在根 flake.lock。";
          };
          allowUnfree = lib.mkOption {
            type = lib.types.bool;
            default = false;
          };
        };
      }
    );
  };

  config = {
    # 必须注册：未注册时 attrset 形式的 class 内容会被 den 当成嵌套 aspect，
    # aspect-settings 的镜像也会把它当子 aspect 走一遍。
    den.classes.devenv.description = "devenv 模块：Env 里按需激活的内容";

    # `resolve` 在 den 文档里标为内部 API；调用点只此一处，升级 den 后先看这里。
    flake.devenvModules = lib.mapAttrs (
      name: _: den.lib.aspects.resolve "devenv" den.aspects.env.project.${name}
    ) config.env.projects;
  };
}
