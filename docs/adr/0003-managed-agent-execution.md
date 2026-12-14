# 受管 Run：Role 叠加到原生 harness，由 Main Run 委派

状态：已实现（第 1 到第 5 片，2026-12-14），剩余事项见 `trait/ai/automation/automation.nix` 文末的分片表。初稿 2026-12-08，2026-12-10 修订。

保留原生 `claude`、`codex` 入口，另外提供 `infra agent`。`infra agent run` 在当前终端启动一个带 Role 的原生
harness 对话（Main Run）；它用 `infra agent spawn` 把工作委派给其它 Role 的 harness 进程（Delegated Run），
后者在 Rex 标签页里运行，用户看得见、可以接管。Role 是 store 里的只读产物，经 harness 的启动参数叠加到用户
日常的配置目录上。计划、分工和结果处理由 Main Run 里的模型决定；程序只负责启动、记录、互斥和回收。

这样做是因为框架只该补上 harness 原生做不到的四件事：跨 harness 的 Role、与开发环境组合、独立于对话的记录、
在 Rex 里可见可接管的委派。其余一律沿用原生行为，受管 Run 与用户日常的 `claude`、`codex` 只差 Role 声明的部分。

本文只记录取舍。术语、规则和各动作的行为写在实现位置的注释里，入口是 `trait/ai/automation/automation.nix`
的开头注释；实现分片与验收方式也在那里。

## Considered Options

- **在 Claude agent teams 或 `claude --bg` 之上构建**：不用自己管进程和回收。但它们只属于一种 harness，
  执行过程对用户不可见，也没有独立于对话的记录。
- **每个 Role 一个独立配置目录**：隔离最干净。但配置目录同时装着历史、插件和登录状态，每多一个 Role 就多一套
  要维护的登录，受管 Run 的行为也会和日常使用逐渐分叉。
- **与开发环境并列的 Agent 环境（初稿的 AgentEnv，放 `env/agent/`）**：概念上对称。但它没有自己的内容：
  harness 配置归 harness，Role 归 `ai/role`，剩下的只是一次启动时的参数拼接。
- **启动时选定模式（初稿的 `run <chat|workflow|daemon>`）**：模式要求启动前就决定这段对话是什么，实际是聊到
  一半才明确要做任务。现在任务由用户在对话中触发 Playbook 开始。
- **按 git 仓互斥、由程序为每个写任务分配 worktree**（初稿）：并行度更高。但 submodule monorepo 的子仓是联合
  开发的，一个子仓的改动会影响其它子仓的测试；submodule 的多 checkout 本身也有限制。现在互斥的单位是启动
  目录（Root），并行开发沿用用户自己的 worktree。
- **记录放执行主机本地的状态目录**（初稿）：不污染项目目录。但记录应该跟着工作区走，共享文件系统上的其它
  机器要能查看。现在放 `<Root>/.infra-agent/`，经 `.git/info/exclude` 忽略。
- **程序内置各 harness 的启动方式**：实现直接。但 harness 的差异会漏进程序。现在各 harness 在构建时把 Role
  渲染成启动说明、汇总成一张表，程序只查表，测试可以用假的 harness 条目。

## Consequences

- **委派只有一层。** Delegated Run 不能再委派；需要更深的分解时用 harness 内置的子 agent。
- **同一个 Root 内不能并行写。** 一个 Root 同时要么若干读的 Run，要么只有一个写的 Run。
- **互斥和委派限制是防误操作，不是安全边界。** 占用登记是文件内容，不阻止任何进程读写文件；Main Run 自己的
  写入只受运行协议约束。
- **只读的 Run 用沙箱强制，可写的只有它自己的 Run 目录。** 它因此跑不了会往项目目录写产物的测试；
  `report` 也只能写 Run 目录，占用登记的释放和日志由沙箱之外的动作（Main Run 的 `wait`、`show`）对账完成。
- **Job 归属于启动它的主机**，其它机器只能查看，首版不做跨机接管。
- **恢复不还原旧版本。** 恢复时用当前 generation 重新渲染 Role 和插件，Infra 在此期间的改动会带进恢复后的 Run。
- **叠加不等于隔离。** 用户级 settings 的内容仍然生效，叠加的列表项是合并还是覆盖须按锁定的 CLI 版本实测。
- **持续职责（初稿的 Daemon）推迟。** 它需要可靠的事件唤醒，首版不建设。
