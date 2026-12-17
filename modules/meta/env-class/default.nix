# Env 的输出侧：den 的第四个 class `devenv`，以及它对应的 flake 输出。
#
# class 与输出一一对应：nixos → nixosConfigurations，homeManager → homeConfigurations，
# devenv → devenvModules.<project>。能力（trait/dev/…）在 `devenv` class 下写按需的一面，
# Project（trait/env/project/…）用 includes 把它们组合起来，这里把组合结果解析成一个 devenv 模块，
# 由 devenv 命令行导入（外壳的生成与绑定见 trait/env/runtime）。
#
# devenv 求值时不在任何 entity 的 pipeline 里：`devenv` class 里不能要 `host` / `user` / `settings`。
# `{ host, ... }:` 形式的内容会被 den 静默丢弃，`{ settings, ... }:` 会直接报错。
# Env 需要 entity 参数时，由 `homeManager` class 把参数写成文件、Env 求值时读取（见 trait/env/env.nix）。
#
# 为什么 Env 留在 den 里：「常驻还是按需」是能力的一个跨切面维度，和系统层 / home 层一样不该各建一棵
# 平行的目录树；一个 flake 本来就能为不同用途锁定不同版本，Project 需要的独立版本（如为 CUDA cache
# 选定的 nixpkgs）声明为根 flake 的额外 input 即可，不构成把内容放到 den 之外的理由。
#
# 否掉的做法：
#   - 根目录一棵独立的 devenv 文件树（最初的 `devenvs/`）：实现最简单，环境只读自己的几个文件。但同一个
#     能力（C++ 工具链）要在 trait/dev/lang 和它那边各写一份，根目录还出现没有 owner 的内容。
#   - 全部写在 `homeManager` class，由 home-manager 单独求值每个 Env：能力真的只写一份，entity 参数天然
#     可用。但改一个 Env 要 switch 才生效，现有模块要整体重写，还要放弃 devenv 的 tasks 与 uv 集成。
#   - flake 输出做成 `devShells`（`devenv.lib.mkShell`）：实测首次构建约 15 分钟（每换一个 nixpkgs 版本
#     重来），在绑定的代码仓里 `devenv tasks` 与 `devenv test` 不可用。
#   - flake-parts devShells 加 nix-direnv：uv/venv、libcuda 接入、tasks 都得自己写，每个代码仓还要放
#     一个 `.envrc`。
#
# 代价：进入 Env 要求值整个 Infra flake（import-tree 会读 modules/ 下所有文件），由此而来的 fixed / live
# 两种绑定见 trait/env/runtime/devenv.nix。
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
