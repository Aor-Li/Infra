# Env 留在 den 内：devenv class 加 flake 输出

按需激活的环境（Env）原先是仓库根目录 `devenvs/` 下一棵独立的 devenv 文件树，不属于 den。现在
它完全留在 den 里：能力在 `trait/dev/…` 的 aspect 上用自定义 class `devenv` 写按需的一面，Project
是 `trait/env/project/` 下的 aspect、用 `includes` 组合能力，`meta/env-class` 把组合结果解析成
flake 输出 `devenvModules.<name>`，由 devenv 命令行导入。Project 需要的独立版本（如为 CUDA cache
选定的 nixpkgs）声明为根 flake 的额外 input，rev 写死。

这样做是因为「常驻还是按需」是能力的一个跨切面维度，和系统层 / home 层一样不该各建一棵平行的
目录树；而一个 flake 本来就能为不同用途锁定不同版本，独立版本不构成把内容放到 den 之外的理由。

## Considered Options

- **根目录保留独立的 devenv 文件树**（原状）：实现最简单，环境只读自己的几个文件。但同一个能力
  （C++ 工具链）要在 `trait/dev/lang` 和 `devenvs/modules` 各写一份，且根目录出现没有 owner 的内容。
- **全部写在 `homeManager` class，由 home-manager 单独求值每个 Env**：能力真的只写一份，entity 参数
  天然可用。但改一个 Env 要 switch 才生效，现有模块要整体重写，还要放弃 devenv 的 tasks 与 uv 集成。
- **flake 输出做成 `devShells`（`devenv.lib.mkShell`）**：实测首次构建约 15 分钟（每换一个 nixpkgs
  版本重来），在绑定的代码仓里 `devenv tasks` 与 `devenv test` 不可用。

## Consequences

- **进入 Env 要求值整个 Infra flake。** import-tree 会读 `modules/` 下所有文件，所以读工作区时，
  任何一处改动都让已绑定的环境重新求值，Infra 有语法错误时进不了环境，devenv 不会回退到上一次成功的
  结果。因此绑定默认读 switch 时固定下来的那份 Infra，读工作区是显式的调试开关
  （`infra env bind --live`）；代价是 Env 的定义改了之后要 switch 才对默认绑定生效。
- **devenv 求值时没有 entity。** `devenv` class 里不能用 `host` / `user` / `settings`：前两者的内容
  会被 den 静默丢弃，后者直接报错。Env 需要 entity 参数时，由 `homeManager` class 把参数写成文件、
  Env 求值时读取。
- **依赖 den 的 `den.lib.aspects.resolve`**，它在 den 文档里标为内部 API。调用点只有
  `meta/env-class` 一处。
- **home-manager 的产物现在包含本仓库源码的 store 路径**（固定版本的外壳要指向它），所以任何提交都会
  产生一个新的 home 代际，不能再用「构建产物路径不变」来验证纯重构。
