# 独立构建 DevEnv 与 AgentEnv，由 coordinator 推进托管会话

状态：**设计已确认，待实现**。日期：2026-12-08。

本 ADR 是开发交接依据。本文的目录、命令和运行协议是目标设计，尚未实现；本次只同步设计文档、规则入口和注释，没有新增可执行能力，也不要求 switch。实现中的具体接口可以按验证结果细化，保留下述职责和使用语义。

## 决策

开发环境和 Agent 环境独立构建，在执行时组合。保留原生 `claude`、`codex` 入口，同时提供 `infra agent run <chat|workflow|daemon>`。托管会话先开启一个可持续对话的 harness，总控以 **coordinator Role** 运行，与用户明确任务并落盘后，自行执行或委派其它 Role。

总控决定计划、分工、下一步与结果处理。程序负责环境准备、持久记录、进程控制、事件交付和恢复。Workflow 模板提供方法、初始材料和默认策略，不是程序自动执行的固定 DAG。用户通过原生总控对话随时干预执行。

## 一、独立的两种环境

| 对象 | 定义与激活 | 内容 |
| --- | --- | --- |
| DevEnv | Project 定义，绑定工程目录或工作区 | 编译器、依赖、LSP、Python/CUDA 与工程变量 |
| Role | harness 无关的职责定义 | 指令、skill 需求、职责范围、工具及权限需求 |
| AgentEnv | 启动进程时组合 harness、可选 Role 与资产 | 不含秘密的原生配置、启动参数、工具接口 |

DevEnv 可独立供人、构建程序或 agent 使用；AgentEnv 可跨工程使用，也可用于没有 DevEnv 的研究任务。Role 按进程选择，不能因 `cd` 隐式改变。一次执行使用 `工作目录 + DevEnv（可选）+ AgentEnv + 本次输入`，不预建 Project × Role × harness 的所有组合。

AgentEnv 的独立构建首先意味着可独立生成配置和启动入口，不要求第二个 devenv shell 或新的 den class。harness 自身的配置转换留在各 harness owner；环境组合不重复定义能力。AgentEnv 保留开发工具链，不整体覆盖 DevEnv 的 PATH、CC、Python 等变量。

本仓 Project 当前使用 devenv 自带的目录 hook，**不依赖 direnv**，也不在代码仓生成 `.envrc`。拆分环境不包含迁移激活工具。受管启动应显式激活预期 Project，不依赖交互提示符是否触发 hook。

## 二、四种调用方式

以下是实现后的目标命令：

```sh
# 原生交互：不注入 Role，不创建托管任务
infra agent run chat --harness claude

# 角色交互：使用指定 Role，由人通过对话推进
infra agent run chat --harness codex --role reviewer

# 有限目标的托管会话：由 coordinator 推进
infra agent run workflow --harness claude --name cache-fix

# 持续职责的托管会话：由 coordinator 响应事件并推进
infra agent run daemon --harness codex --name ci-watch
```

未指定 harness 时使用显式配置的本机默认值。`agent` 是领域，`run` 是动作，`chat|workflow|daemon` 是模式参数；模式后不再设子命令，遵守 `infra <领域> <动作> [参数…]`。

| 模式 | Role | 谁推进 | 记录与生命周期 |
| --- | --- | --- | --- |
| chat | 无或显式指定 | 用户 | 保留 harness 自己的对话；无任务计划和验收记录 |
| workflow | coordinator | 总控结合用户指示 | 持久目标、计划、执行与交付物；有限目标完成后结束 |
| daemon | coordinator | 事件到达后由总控判断 | 持久职责与事件记录；持续运行至停止条件满足 |

统一入口复用环境解析、harness 选择和启动准备；直接运行 `claude`、`codex` 仍然有效。不带 Role 的 chat 不注入“默认通用 Role”或自动化指令。chat 默认可在当前终端运行，按需选择 Rex window/pane；workflow/daemon 默认创建对应 Rex session。统一发现和接入原生会话，不要求把它转换为托管任务。

### 监管动作

```text
infra agent list                    列出可发现的会话，显示模式和管理能力
infra agent show <session-id>        查看记录、执行、问题和交付物
infra agent attach <session-id>      接入已有会话；托管模式默认进入总控台
infra agent pause <session-id>       暂停新的派发，说明已有 worker 如何处理
infra agent resume <session-id>      检查并继续，不重复启动现存总控
infra agent stop <session-id>        停止后续工作并协调现有执行，保留记录与产物
```

`run` 创建，`attach` 接入，`resume` 恢复。pause/resume/stop 的托管语义适用于 workflow/daemon；普通 chat 的不适用操作须给出明确说明。暂停派发与中断正在运行的 worker 是不同操作，不能用同一个状态含糊表示。具体筛选、布局及工作目录选项在实现时确定。

## 三、总控是普通 Role，模式是会话属性

coordinator 与 implementer、reviewer 使用同一套 Role 机制。coordinator 的职责是明确目标、维护计划、选择执行方式、委派、回收结果、响应用户并整理交付物；它的特殊能力来自协调工具与持久记录接口。

Workflow/Daemon 模式、具体目标、计划、worker 列表和当前进度是 Session/Task 数据，不写进通用 coordinator Role。两种托管模式复用 coordinator，仅注入不同的模式上下文和操作方法；不复制两个顶层 agent 类型。

### 启动与执行

1. `run workflow/daemon` 创建 Session ID、记录目录、manifest、事件接口和 Rex session，准备总控 AgentEnv；工程信息可来自当前目录或显式参数。
2. 在主 window 开启默认或指定的原生交互 harness，注入 coordinator、模式、记录位置与操作 skill。总控台本身就是对话界面，不另造固定流程页面。
3. 总控与用户明确目标、范围、验收或长期职责。已有信息充分时直接整理，不增加重复确认环节。
4. 总控先保存任务说明和当前计划，再执行。尚未明确需求时不提前创建全部 worker/worktree。
5. 总控根据情况直接工作、调用 harness 内部 subagent，或通过受管接口启动其它 Role。
6. worker 保存结果、证据和问题，关联 Run/Task 后回报；总控回收结果、修订计划、继续执行或询问用户。
7. 用户在总控对话中随时改向、要求检查、暂停或结束；总控记录变化并协调已有执行。直接接管 worker 前先协调控制权。

跨 Role 的候选入口为 `infra agent spawn --role <role> …`，参数通过实际用例确定。总控选择 Rex window/pane，由支撑程序完成 Run 登记、环境与工作区准备、启动及回报关联。可采用类型化工具调用，但须复用同一实现；裸开 pane 不应绕过 Run 登记。短任务可继续使用 harness 内置 subagent，不强制全部外部化。

```mermaid
sequenceDiagram
    participant U as 用户
    participant I as Infra 运行支撑
    participant C as coordinator harness
    participant W as worker Role
    U->>I: infra agent run workflow/daemon
    I->>C: 创建环境、记录和 Rex 总控台
    U->>C: 对话明确目标与约束
    C->>I: 保存目标、计划和关键决策
    C->>I: 按需启动 Role，选择 window/pane
    I->>W: 准备 DevEnv + AgentEnv，登记并启动 Run
    W->>I: 保存结果、证据和问题
    I->>C: 交付关联事件
    U->>C: 随时讨论、改向或暂停
    C->>I: 更新计划、继续委派或结束
```

### Daemon 的空闲与唤醒

Daemon 围绕长期职责，需明确关注对象、事件源、单次工作范围、资源限制与停止条件。空闲时不要求模型持续生成。计时器、外部事件或 worker 回报到达后，机械的交付机制唤醒/恢复总控，由总控决定是否行动和如何行动。

仅打开长期对话不构成可自动推进的 Daemon。首版必须验证所选 harness 的可靠事件交付；不支持时显示待处理通知和能力缺口。需要无人接入、主机重启后仍响应事件时，显式启用运行支撑服务。事件源负责唤醒，不决定业务步骤；首版不建设中央调度服务器。

## 四、持久身份、记录与恢复

| 对象 | 责任 |
| --- | --- |
| Session | 控制台的稳定身份、模式、环境引用和 Rex 关联 |
| Task | 具体目标、约束、验收和交付物；Daemon 可产生多次 Task |
| Run | 一次实际 harness 执行及 attempt、主机、工作区、对话 ID、日志 |
| Rex session/window/block | 终端与布局资源，其 ID 单独关联 |

同一个 Session 同时只有一个总控执行拥有推进权。harness 内部 subagent、外部子 Task 与 Rex block 分别记录。Session 的 active/waiting/paused/completed 等语义状态与 Run 的进程状态分开；Daemon 空闲不表示职责完成。

每个托管 Session 使用独立可写目录，初步布局为：

```text
manifest.json    身份、模式、固定版本、Run/Rex 关联
task.md         目标、范围、验收或持续职责
plan.md         当前可修订计划
journal.jsonl   关键决策、委派、结果与干预事件
runs/           各次执行的输入、状态和结果
artifacts/      报告、测试记录等交付物
```

总控维护语义内容，通过记录接口原子写入和追加事件；运行支撑维护资源与进程事实；worker 提交自己的结果。文件格式是初步方案，不维护会独立漂移的第二份正文。引入 SQLite 时明确单一写入者及文件投影关系。记录放执行主机本地用户状态目录，首版数据库不置于共享 NFS。

harness 保留私有对话历史；目标、计划、决策和证据独立落盘。恢复、上下文压缩或更换 harness 时读取工作记录，不仅依赖长对话记忆。不承诺跨 harness 完整迁移私有对话内部状态。

恢复统一由运行支撑负责：Rex 恢复受管启动入口及 Session ID，入口检查运行锁、原 Run、工作区与环境，再继续指定 harness 对话。避免 Rex 和支撑程序分别恢复同一个 worker。用户输入与 worker 事件有序交付，不盲目向忙碌终端拼接输入。

Session 记录实际解析的 Infra、harness、Role/skill 和环境产物路径，维护恢复所需 GC roots。当前 fixed Project 绑定会随 switch 前进，只保存稳定绑定名不足以恢复旧版本。保留原生运行所需的可写目录；凭据仅保存引用，不写进 store、manifest 或日志。

创建持久记录后再发起外部动作。数据库事务无法与进程启动、代码修改或创建 PR 一起原子提交，恢复时先核对事实，必要时用稳定动作 ID 去重。失败重试保留前次证据并记录新 attempt，不能假定修改代码天然幂等。

## 五、与 skills、权限和工作区的关系

Role 引用 Matt Pocock 等固定版本 skills，不复制其流程。`code-review` 本身会启动子 agent，`tdd` 等可能要求人工检查点；总控负责满足输入与能力要求，并处理等待。每次委派明确内部编排由谁负责，避免外层和 skill 重复派发。保持 skill 原文；需要改变内部流程时使用明确命名的派生版本。

配置叠加、独立配置目录、worktree 和权限限制分别处理。Role 声明职责与权限需求；任务授权可进一步缩小，harness/OS 执行实际支持的限制。只写“不修改文件”不等于强制只读。委派深度和外部任务并发通过启动接口约束；内部 subagent 的精确资源控制须逐 harness 验证。

工作区按独立写任务分配，不按 agent 数量机械创建。审阅针对固定 base/head SHA；跑测试的 reviewer 使用固定 revision 的独立工作区。含 submodule 的 superproject 需验证 worktree，必要时用独立 clone。新工作区检查自己的 Project 绑定，不复制 `.devenv` 缓存与授权记录。

## 六、仓库归属与依赖

以下为目标目录；按实现需要逐步增加，汇总点遵守 `X/X.nix`，aspect 路径与 trait 目录一致。

```text
modules/aspects/trait/
├── ai/
│   ├── harness/                 安装、原生配置转换、执行/恢复适配
│   ├── account/                 账号选择与认证引用
│   ├── role/                    coordinator 与 worker 的通用职责和资产
│   └── automation/
│       ├── automation.nix       能力入口与类型化控制接口
│       ├── runtime.nix          记录、事件、受管启动与恢复
│       └── template/            Workflow/Daemon 启动材料和协作方法
├── dev/
│   ├── lang/                    开发工具链能力
│   └── shell/multiplexer/rex.nix Rex 程序、连接与通用会话控制
├── env/
│   ├── project/                 DevEnv：工程开发能力的组合
│   ├── agent/                   AgentEnv：harness、Role 与资产的组合
│   └── runtime/
│       ├── devenv.nix           Project 绑定与显式激活
│       ├── direnv.nix           现有 .envrc 支持，Project 不依赖它
│       └── execution.nix        DevEnv、AgentEnv、Rex 与运行支撑的接线
└── cli/
    └── agent/                   run、查询、监管及主动委派入口
```

`env` 只组合，状态与事件实现归 `ai/automation`，harness 原生差异归 `ai/harness`，Rex 配置归自己的 owner。`env/runtime/execution.nix` 准备可执行入口交给低层；`ai/automation` 不读取 `env.projects`、不调用 `infra env`、不依赖固定绑定目录布局，保持 `dev / ai → env → cli`。

能力通过有类型、默认 null 的 `aor.control.<能力>` 公开接口；CLI 转调这些接口并报告本机可用条件。协调 skill 和记录协议归 automation，Role 的通用职责归 role，模板只组合材料。纯启动包装不另占命令，`infra agent` 提供的是本仓的环境选择、角色和会话能力。可选能力由 entity 显式 include，基线不自动加入自动化指令；Project/AgentEnv 定义不由 entity 增删组成。

## 七、实现顺序和完成条件

1. **环境与 chat**：一个 Project、两个并发 Role；原生入口、不带 Role 的 chat 和角色 chat 均可用，Role 退出/并发不污染用户与工程配置。
2. **Workflow 总控台**：`run workflow` 创建记录、进入 coordinator 对话；明确目标后落盘并完成简单任务，支持人工改向和重新接入。
3. **跨 Role 委派**：总控通过统一接口在 Rex window/pane 启动 worker，回收证据并调整计划；验证固定 commit 审阅、等待与暂停语义。
4. **恢复与第二种 harness**：重启支撑进程/Rex 后恢复固定环境与对应对话，不双启动；用第二种 harness 的真实差异细化适配。
5. **Daemon**：对话定义长期职责，验证一次事件唤醒、任务处理、回到等待以及停止条件；有需求再加入主机常驻服务。

每个切片只实现需要的接口，不预建通用 DAG、多后端插件框架或中央调度器。远端执行首先复用执行主机上的 Rex 和本地记录。

关键验收：启动 workflow/daemon 首先进入总控对话；已有明确要求不重复询问；关键计划与改向落盘；人工输入和回报有序；并发配置不覆盖；缺少预期 Project 激活明确失败；结构化错误不误报完成；任务完成有独立证据；固定审阅不复用于新 commit；恢复不丢失角色/版本且不双启动；缺少委派/唤醒能力明确报告；日志和配置产物不含凭据。

## 八、调研依据与实现前核验

以下是 2026-12-08 查询的官方资料。具体参数、配置叠加、交互恢复和权限行为须用 Infra 锁定的 CLI 版本验证，线上最新文档不能代替兼容性验证。未运行 GPU 或 harness 实验。

- [Claude CLI](https://code.claude.com/docs/en/cli-reference)、[settings](https://code.claude.com/docs/en/settings)：单次 settings 覆盖仍可能继承配置和合并列表，配置叠加不等于隔离。
- [Claude 环境变量](https://code.claude.com/docs/en/env-vars)、[认证](https://code.claude.com/docs/en/authentication)：专用配置目录也涉及历史、插件和认证；避免无意继承 API key 改变账号/计费路径。独立 HOME、认证刷新和 Keychain 行为须核验。
- [Claude 程序执行](https://code.claude.com/docs/en/headless)、[Codex 非交互执行](https://developers.openai.com/codex/noninteractive/)：worker 可采用结构化输出与指定会话恢复；输出结构不证明任务成功，也不保证可无损接管交互。
- [Codex 配置](https://developers.openai.com/codex/config-advanced/)、[认证](https://developers.openai.com/codex/auth/)：CODEX_HOME 不只影响角色配置，也影响历史和文件型认证；profile 格式及恢复选项按固定版本核验。
- [Rex 恢复](https://www.superlogical.com/rex/docs/features/session-restore)、[恢复协议](https://www.superlogical.com/rex/docs/build/program-resume)：恢复程序可能使用新终端环境，因此受管入口必须重建 DevEnv/AgentEnv。
- [direnv 手册](https://direnv.net/man/direnv.1.html)、[exec 源码](https://github.com/direnv/direnv/blob/master/internal/cmd/cmd_exec.go)：显式执行仍需检查 cwd 与预期绑定；本仓实际 Project 激活以 `env/runtime/devenv.nix` 为准。
- [Git worktree](https://git-scm.com/docs/git-worktree#_bugs)：submodule 多 checkout 有限制，工程工作区策略需验证。
- [持久执行](https://docs.temporal.io/workflow-execution)、[幂等与重试](https://docs.temporal.io/activity-definition#idempotency)：用于借鉴恢复和外部动作去重原则，不要求引入 Temporal，也不声称具备其完整重放保证。
