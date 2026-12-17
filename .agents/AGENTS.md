# 配置结构与归属原则

Claude Code、Codex、Cursor 与 OpenCode 共用的项目规则正本；各工具的兼容入口只负责加载它。
新增、移动任何配置前先读本文；与本文冲突的改动要么改代码，要么先改本文。

## 0. 文档与注释

- **说明下沉到叶子**：说明与描述写在最深的相关 `.nix` 文件的开头注释里，局部术语、新增步骤、
  边界也定义在那里；取舍（为什么这样做、否掉了哪些方案、带来什么代价）同样写在实现它的那个文件里。
  本文只放跨目录的规则和指向叶子的指针。不建 `docs/`，不写 ADR，不新建 README，不建全局术语表。
- **计划与待办和取舍放同一处**：设计、进行中的开发计划、待办都写在实现它的那个文件里——只涉及一个文件
  写进它的开头注释，涉及多个文件或目录写进公共目录的汇总点 `X/X.nix`。不建 `todos/`。做完就删掉对应的行，
  仍然成立的内容改写成说明或取舍留下。
- **用标记开头，方便检索**：写成 `# TODO: …`，大写、紧跟冒号（编辑器插件靠冒号识别），一条标记一件事。
  只用这五个，都是 todo-comments.nvim 默认认得的：
  `TODO` 还没做的事；`FIXME` 已知是错的或坏的，要修；`HACK` 权宜的写法，写明正确做法或解除条件；
  `WARN` 改动这里容易踩的坑；`NOTE` 代码里读不出、读者必须知道的事实。
  排查用的临时代码不设标记，提交前删掉。VS Code 侧的标记表在 `trait/dev/editor/vscode/settings.json`。
- **每个 trait 文件第一行**写 `# 提供：<本文件提供的能力>`。写不出来 = 归错地方了。
- **汇总点 `X/X.nix` 的注释**写该层的「问：」和每个子节点一行说明，预留槽位也列在这里。
- **精简，代码自解释**：注释只写代码里读不出的事实——原因、约束、坑。

## 1. 分层

```
modules/
├── flakes/        flake 自身：外部 input 与顶层 flakeModule
├── meta/          框架层：den 自己的形状（schema/、aspect-settings/、env-class/）
└── aspects/
    ├── default/   基线：所有实体都吃到的 den.default
    ├── entity/    谁：hosts/、users/、homes/（standalone）与 devices/，只声明身份 + include 哪些 trait
    └── trait/     配什么：唯一定义能力的地方
```

- **仓库根目录只放** `flake.nix`、`flake.lock`、`modules/`、`README.md`、`AGENTS.md`、
  `scripts/`（nix 可用之前要运行的引导脚本，做完检查后转调 flake 应用）。其余一律进 `modules/`
  并找到 owner；需要独立版本的依赖声明为额外的 flake input。
- **`entity` / `trait` 这一层不参与属性路径**：`trait/dev/dev.nix` 声明 `den.aspects.dev`，
  `entity/hosts/Enten/` 声明 `den.aspects.Enten`。
- **一台机器一个目录**：实体声明（`den.hosts.<system>.<Name>` / `den.homes.<system>."<user>@<name>"`）
  写在自己目录 `default.nix` 的最前面，后面接 `den.aspects.<Name>` 的 includes 与 class 配置。
  横向总览只有 `README.md` 的设备表，增删机器或改身份属性时同步改它。
- **`entity/devices/`** 放不受 nix 管理的外部设备（如 NAS）：只记录身份与入网所需的载荷，
  需要连接它时在该目录提供连接 aspect。
- **组合决策只有两个来源，没有 preset 层**：全体适用 → `aspects/default/default.nix` 的
  `den.default.includes`；个体差异 → `entity/hosts/<Host>/default.nix` 显式 include。
  基线只放真正全体适用的东西，可选部分一律由 entity 加进来（module 系统里 include 容易、移除难）。
  机器超过 8–10 台、或出现无法从机器属性推导的命名组合时，再考虑引入 preset。
- **host 上 include 一行，系统侧与 home 侧同时生效**：home-manager 作为系统模块运行，用户 `aor`
  include 了 den 的 `host-aspects` battery。
- **standalone（`den.homes`）** 只留给没有 den host 的机器（如 `aor@turbo-ai`）；只对它成立的配置
  用 `osConfig == null` 门控。

## 2. 四条不变式

1. **属性路径 == 目录路径。** `trait/` 内 aspect 名与目录逐段一致；移动目录 = 改 API，一起改。
2. **同一层的兄弟是同一个问题的答案。** 每个中间目录都能写出它向下提的「问：」，写不出来就删掉这一层。
3. **一个程序只有一个 owner**，由它提供的能力（目的）决定，实现形式用门控表达。
   ghostty 是 GUI 程序，提供的是终端 → 归 dev。
4. **跨切面维度用 class、门控与 include 表达**，目录树只按功能分。六个维度：平台、主机角色、
   系统层 / home 层、主题配色、密钥来源、常驻还是按需。

## 3. trait 顶层

问：**这台机器的哪个面向？** 从上往下判定；每层内部的结构见各自的 `X/X.nix`。

```
trait/
├── nix/        在配置 nix 自己
├── system/     登录之前就要成立
├── network/    连通性
├── security/   谁能访问什么
├── repo/       别的工具按路径引用的常驻仓
├── desktop/    图形会话的基础设施
├── dev/        与代码交互
├── ai/         AI 能力
├── app/        日常应用
├── service/    这台机器常驻提供的服务
├── env/        按需激活的环境，只做组合
└── cli/        `infra`：定制能力的命令行入口
```

依赖单向，高层消费低层，低层不知道高层存在：

```
nix → system → network / security → repo → desktop → dev / ai / app / service → env → cli
```

## 4. 归属判定

1. 它提供什么能力？答案唯一 → 归那里。（vscode 是编辑器 → `dev/editor/`；obsidian 是笔记 → `app/`）
2. 答案有两个，其中一个是前提条件（要有图形、要联网）→ 归目的那边，前提用门控。
3. 两个平等的目的，两份配置会在不同时候、为不同理由去改 → 按消费者拆成两个 trait。
   （docker：开发容器归 `dev/`，托管服务归 `service/`。共享一个包可以，共享一段配置才要拆。）
4. 谁都在用、谁都不拥有（字体、配色、CA 证书）→ 上移到所有消费者的共同下游。

判不出来时看它的配置引用了谁，引力方向就是归属方向。

**分类的单位是「会一起修改的东西」**：vscode 的 extensions 与 settings 整个住在
`dev/editor/vscode/`，哪怕里面有 rust-analyzer 和 gitlens。被共享的底层工具归它自己的 trait
（rustc 属于 `dev/lang/rust.nix`），程序只假设它存在。

这些维度各有固定的表达位置：

| 想建的目录 | 正确位置 |
|---|---|
| `theme/` `catppuccin/` | `system/theme.nix`（stylix）；某个程序不要时在它的 trait 里 `stylix.targets.<name>.enable = false` |
| `darwin/` `wsl/` | trait 内的 class + `host.distro` / `host.virt` 门控；平台独有的东西进 `system/platform/` |
| `server-tools/` `laptop/` | entity 里显式 include |
| `home/` 与 `system/` 平行树 | 同一 trait 内的 `homeManager` / `nixos` class |
| `work/` `personal/` | `host.ownership` 派生的具体开关 + 目录级隔离 |
| `devenvs/` | 同一 trait 内的 `devenv` class |

## 5. 门控与选项

- **优先通过 home-manager 配置软件**：有模块用 `programs.<name>` / `services.<name>`，没有用
  `home.packages`。系统层只用于：登录前或无用户会话时就要生效、需要系统级集成、救机基础工具
  （`system/tools.nix`）、或平台只能由系统层安装。
- **include 决定装不装，门控决定装了之后在这个平台上怎么实现。**
- **选项管参数化差异，include 管增量能力**：同一 trait 在两种环境下取不同值 → 选项 + 门控；
  一整类东西只在某种环境下存在 → entity 显式 include。
- **host 的笼统属性只当默认值的来源**：在 schema 里由它推导具体开关
  （`useProxy = lib.mkDefault (config.ownership == "company")`），trait 写 `lib.mkIf host.useProxy`，
  每条都能被单台机器单独推翻。
- **只有单个 trait 关心的开关用 aspect 的 `settings`**：trait 声明 `mkOption`，实体按同样的路径填值
  （`den.hosts.<system>.<Name>.settings.<aspect 路径>.<名字>`），class 里从 `settings` 参数读回。
  `settings` 是保留字。规则与取值来源见 `meta/aspect-settings/default.nix`。
- **公司特有的内容**（内网域名、代理地址、CA、私有 registry）走私有 flake input 或 sops，
  本仓只留开关和引用点。工作 / 个人的隔离尚未落地，判据：泄漏有真实后果 → 新增 user；
  整台机器归公司 → `host.ownership`；只是某些项目属于公司 → 目录级隔离（git `includeIf` + direnv）。

## 6. 文件约定

- 目录 `X/` 的汇总点固定是 `X/X.nix`，只写 `includes` 和该层所有子节点共享的配置。
- `_name/` 前缀表示不参与 import-tree 自动导入，只用于含 `.nix` 的非模块目录（显式 `import` 的
  helper、可能夹带 `.nix` 的第三方载荷）。纯非 nix 载荷目录和特性入口都不加前缀。
- 预留槽位（`terminal/` `prompt/` `multiplexer/` `vpn/` `browser/`）只有一个文件也建目录；
  松散分组攒够 3 个再拆目录。
- 路径从接口读：链回本仓工作区的 out-of-store symlink 写 `config.lib.repo.link ./相对路径`
  （`aspects/default/home.nix`）；其他常驻仓读 `config.aor.repo.residents.<登记名>.path`
  （`trait/repo/repo.nix`）；实体的 home 目录与仓位置选项在 `meta/schema/identity.nix`。

## 7. 动手前先读

| 要做的事 | 先读 |
|---|---|
| 新增、修改或绑定 Env / Project | `trait/env/env.nix`、`trait/env/project/project.nix`、`meta/env-class/` |
| 给能力加按需的一面（`devenv` class） | `trait/dev/lang/clang.nix`；`devenv` class 里没有 `host` / `user` / `settings` |
| 新增或移动 `infra <领域> <动作>` 命令 | `trait/cli/cli.nix` |
| Role、受管 Run、`infra agent` | `trait/ai/automation/automation.nix` |
| 新增 SSH 连接身份或客户端差异 | `trait/network/ssh/README.md`；身份与密文放所属 entity 目录的 `ssh.nix` / `ssh-secrets.yaml`，客户端显式 include 它的 `.provides.ssh` |
| 常驻仓的成员、路径与补齐 | `trait/repo/repo.nix` |
| 给 aspect 加 `settings` | `meta/aspect-settings/default.nix` |
