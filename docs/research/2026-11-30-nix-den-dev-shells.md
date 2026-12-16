# Nix / den 开发 shell：独立锁版与 Agent 组合

调研日期：2026-11-30。依据官方文档、上游源码与本仓库工作区；属于调研建议，未修改配置、运行 switch 或迁移锁文件。Agent 专题见 [补充报告](2026-11-30-agent-roles-and-nix.md)。

## 结论

开发 shell 是否经 den 组织，与它使用哪一版 nixpkgs，是两个独立选择。den 不拥有 nixpkgs；系统、Home Manager、flake-parts 和 shell 可以分别实例化包集合。需要独立升级工具链时，应明确 shell 的 input / lock 边界，而不是通过系统已安装的工具反推环境。[den nixpkgs 指南](https://den.denful.dev/guides/nixpkgs/)

本仓库已有的 **den 管常驻工具，devenv 管进入目录后生效的 Project**，适合继续保留。真正需要补强的是锁版范围：当前项目固定了 nixpkgs，但共享模块来自可变的本地 Infra checkout，运行的 devenv CLI 又来自系统侧。它们没有同时冻结。

## 1. 官方和上游实际采用的几条路径

| 路径 | 组织方式 | 独立版本来源 | 适合情形 |
| --- | --- | --- | --- |
| `pkgs.mkShell` + `nix develop` | 标准 `devShells.<system>.<name>` | 项目自己的 flake.lock | 环境较简单，重视标准入口 |
| flake-parts + mkShell / numtide/devshell | `perSystem.devShells`，或 devshell 模块 | 同一 flake 中的另一个 input，或单独 flake | 希望保留模块组织与命令菜单 |
| den aspect 导出 devShells | output class 参与 den 组合 | 在 output 中显式使用另一包集合 | 确实需要复用 aspect 的组合关系 |
| 独立 devenv | devenv.nix / yaml / lock | 独立 nixpkgs、模块来源、语言锁 | 需要 tasks、服务、Python venv、Agent 集成 |
| `shell.nix` + 独立 pin 文件 | 普通 Nix 表达式 | 带 hash 的 source pin，或读取 lock | 不想让开发入口依赖 flake 框架 |

这里 `devShells` 是 Nix 输出名，`numtide/devshell` 是一个具体工具，`devenv` 是另一个工具，三者不能混称。[mkShell](https://nixos.org/manual/nixpkgs/stable/#sec-pkgs-mkShell)、[devshell 的 flake-parts 接入](https://flake.parts/options/devshell)、[devenv 基础](https://devenv.sh/basics/)

**den 自己就是第五种路径的实证。** 它的 `shell.nix` 读取 `templates/ci/flake.lock`，取 nixpkgs URL / narHash，经 `fetchTarball` 导入后调用 mkShell；不是先构建某个 host 再从 host 导出开发工具。这说明 den 的开发环境完全可以保持普通 Nix 入口。此例复用了 CI lock，不能据此声称每个 shell 都有单独 lock。[上游 shell.nix](https://github.com/denful/den/blob/main/shell.nix)

## 2. 不离开同一个 flake，也能独立 pin

概念示例，`<REV>` 需替换为实际 commit；未执行：

```nix
# flake inputs：系统与 shell 各有一个 nixpkgs 节点
inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
inputs.nixpkgs-project.url = "github:NixOS/nixpkgs/<REV>";

# flake-parts 模块
perSystem = { system, ... }:
  let
    projectPkgs = import inputs.nixpkgs-project { inherit system; };
  in {
    devShells.project = projectPkgs.mkShell {
      packages = [ projectPkgs.clang projectPkgs.cmake ];
    };
  };
```

推论：两份 input 可以存在一个 lock 中，按 input 名分别更新；“同一个 lock”不表示“同一个版本”。不要令 `nixpkgs-project.follows = "nixpkgs"`，否则刚建立的版本边界就被合并了。要进入 shell，仍然只需 `nix develop .#project`。[Nix flake input / follows / lock](https://nix.dev/manual/nix/latest/command-ref/new-cli/nix3-flake)

这里用局部 `projectPkgs`，比把整个 `perSystem._module.args.pkgs` 换掉更窄：后者也会影响同一个 perSystem 内的其它输出。系统 host 的包集合则由自己的模块构建，不会因为 perSystem 的 pkgs 改了就自动改动。[flake-parts 参数](https://flake.parts/module-arguments.html)、[den 包集合边界](https://den.denful.dev/guides/nixpkgs/)

如果环境需要完全独立的升级节奏，可放到 `devenvs/` 下另一个 flake 根或独立仓库，拥有自己的 lock；不需要为了独立 pin 就分仓。代价是多一份输入图和升级入口。这是根据 Nix 输入图机制得出的设计判断。

## 3. den 内部怎么接 shell

当前官方指南支持 aspect 的 `devShells` class，也允许直接写普通 flake-parts 输出。导出 class 的 aspect 必须被实际 include；独立于 host 的输出应从 `den.schema.flake-system.includes` 到达，而不是仅定义一个无人 include 的 aspect。`devShells` 输出模块中可显式导入项目自己的 nixpkgs。[输出指南](https://den.denful.dev/guides/flake-outputs/)

已额外核对本仓库 `flake.lock` 的 den commit `fa26ee39207d7d1eb2a29ad4e51c4765ce716338`：其 `modules/policies/flake.nix` 已注册 devShells class 与导出路由，默认输出参数中的 pkgs 来自根 `inputs.nixpkgs.legacyPackages.<system>`。所以 **默认值会共享版本，但机制没有要求共享版本**。[已锁定版本源码](https://github.com/vic/den/blob/fa26ee39207d7d1eb2a29ad4e51c4765ce716338/modules/policies/flake.nix)

对本仓库的建议：仅当有明确的跨 class 组合需求，才把开发能力接到 den 自定义 class。现有 AGENTS.md 已将环境内容放在 `devenvs/`，本次没有理由为锁版去改这个边界。若以后要让同一能力同时服务常驻配置与按需 Env，可抽取显式接收 `pkgs` 的定义或独立模块，让两侧分别传入包集合；不要把求值完成的 host derivation 当作工具链复用接口。此为建议，尚无实现。

## 4. devenv 的独立 pin，以及本仓库的差距

官方默认流程是 `devenv.yaml` 描述输入，`devenv.lock` 保存解析后的版本；也可在 URL 中直接固定 rev。当前仓库的 cutlass / flash-attention 都将 nixpkgs 固定到 `f20cd90e28fe0403873f473b29e42662cd86e8c4`，与根 flake 当前的 `93a9ed0a866099a230ed5146a5bb7d16fd5c9b14` 不同。**工具链已经独立于 den 系统 pin。** [输入文档](https://devenv.sh/inputs/)

本地证据：`devenvs/projects/{cutlass,flash-attention}/devenv.yaml`、根 `flake.lock`、`modules/aspects/trait/dev/env/devenv.nix` 和 `devenvs/docs/adr/0001-devenvs-locking-and-toolchain.md`。本地 CLI 输出为 `devenv 2.4.0 (aarch64-darwin)`。

应把“锁版本”拆开验收：

| 对象 | 本仓库现状 | 若要求严格重放 |
| --- | --- | --- |
| nixpkgs 工具链 | 项目 YAML 写死 commit | 已有基础，继续按项目升级 |
| Python 依赖 | pyproject.toml + uv.lock | 保持独立语言锁 |
| 自有环境模块 | 相对 import 当前 Infra 工作区 | 记录/固定 Infra commit，或固定模块 source input |
| devenv 模块代码 | 项目 YAML 未显式固定 devenv input | 核查实际解析来源并显式 pin |
| devenv CLI | trait 安装系统 pkgs.devenv | 独立 launcher / package pin，配合版本约束 |
| 间接输入 | ADR 将目标目录 lock 视为缓存 | 审计完整输入图后再判断能否删除重建 |
| 外部状态 | checkout、驱动、账户、服务等 | 分别记录必要条件；Nix 锁不能覆盖所有状态 |

上表后三项的含义是“尚未建立完整重放证据”，不表示已经复现到版本漂移故障。尤其不应将“YAML 中手写的 input 都 pin 了”推导为“所有传递依赖都已 pin”。官方提供 `require_version`，可限制 CLI 或要求 CLI 与 devenv 模块版本相符；它负责检查版本，不负责自动安装对应 CLI。[YAML 版本约束](https://devenv.sh/reference/yaml-options/#require_version)

本地 `path:` 是 live source，修改模块会立即改变环境；适合个人迭代。远端 source 则通过目标目录 `devenv.lock` 锁住。若要继续保持上游代码仓零配置，可另行设计 Infra 中的 lock 清单与启动器；不能直接照搬“提交目标 lock”而破坏现有约定。[out-of-tree 指南](https://devenv.sh/guides/out-of-tree-devenvs/)

**版本陷阱：** 当前官网把完整远端 YAML 加载、远端 YAML 递归组合标为 **2.4.1** 特性，而本机为 **2.4.0**。本地 path 方案与远端发布方案必须分开评估；不要未经升级测试就把现有 `path:` 改成远端 URL。另一个细节是远端 imports 不合并被引用仓库的 lock，根环境拥有最终 lock；同名 input 以根声明为准，要保持独立版本应使用不同 input 名。[imports 规则](https://devenv.sh/composing-using-imports/)

## 5. 与 Agent 组合的方向

现有 README 正在使用 `Runtime(Project + Agent)`，这个模型可以落到现成机制上：Project 提供编译器、依赖与 tasks；Agent 提供角色 prompt、skills、MCP 和 agent 自身权限配置；devenv profiles 用来组合运行。profile 是模块组合，**不会自动产生另一套独立 lock**。需要不同项目使用不同角色或 CLI 版本时，要继续显式划分 source input。[profiles](https://devenv.sh/profiles/)

最直接的候选是 devenv 官方 Claude Code 模块，另有 llm-agents.nix 管 Agent CLI 软件来源。但 Claude 模块会向工作目录生成 `.claude/` 等配置，不能直接等同于“退出环境配置即撤销”。要满足本仓库 Env 定义，需要专用启动器或其它经过验证的配置作用域方案。跨 Codex / Claude Code / OpenCode 的统一角色定义需要适配层，权限语义不能假定相同。[Claude 集成](https://devenv.sh/integrations/claude-code/)。具体功能、示例和隔离边界见[Agent 专题](2026-11-30-agent-roles-and-nix.md)。

建议下一步只选一个 Project、一个 Agent role 做可选试验，先验收：系统升级后 Project pin 不变；角色切换不污染常驻配置；非交互任务进入同一个环境；删除缓存后的输入与工具版本可核对。完成后再决定是否把能力定义统一到 trait。以上均为调研后的后续建议，本次没有执行。
