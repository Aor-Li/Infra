# Agent 角色与 Nix 开发环境的组合

调研日期：2026-11-30。只核对上游文档与源码；没有安装、切换或运行这些集成。本次不变更 Infra 配置。

## 结论

这件事已有可用的组件，最直接的角色组合范例来自 **devenv 的 Claude Code integration**。但要分别看三层：角色 prompt/skill、可执行工具环境、进程访问权限。一个 Nix module 可以把三层的声明放在一起，不代表三层具有相同的生命周期或隔离保证。

结合本仓库现有 [Env 定义](../../devenvs/README.md)，更合适的方向是继续讨论 `Runtime(Project + Agent)`：Project 选择工具链，Agent 选择角色与 agent 配置，Runtime 激活组合。下述项目提供组件与参考，不直接替代这套模型。

## 现成方案各管哪一层

| 上游 | 解决的问题 | 边界 |
| --- | --- | --- |
| devenv Claude Code integration | 用 Nix 声明角色、skill、hook、MCP | Claude 专用；生成工作目录配置 |
| cachix/devenv-ai-agents | 可 import 的 reviewer、architect 等角色集合 | 示例角色库，不是跨 agent 角色协议 |
| numtide/llm-agents.nix | 锁定与安装 agent CLI 等软件 | 软件供应不等于角色、账号或权限隔离 |
| Kyure-A/agent-skills-nix | 从锁定来源发现、选择、打包与分发 skills | skills 分发，不是完整 agent 运行环境 |
| anthropics/sandbox-runtime | 进程树的文件与网络访问限制 | 独立于 Nix；预览版，需要明确策略 |

依据见下面各节的上游链接；最后一列包含对适用范围的判断。

## devenv：角色可以和开发环境一起声明

官方支持 `claude.code.agents.<name>`，包含 description、prompt、tools、model 与 permissionMode；`claude.code.agent` 可以选择主角色。另有 skills、hooks 与 MCP 配置入口。这已经覆盖“同一开发环境中组合项目工具与指定 agent 角色”的基本表达。角色是独立上下文，skill 则是按需加载的知识，两者不能混称。参见 [官方集成文档](https://devenv.sh/integrations/claude-code/)。

示意代码如下，仅展示组合形状，没有在本仓库求值或运行：

```nix
{ pkgs, ... }: {
  packages = [ pkgs.git pkgs.ripgrep ];

  claude.code = {
    enable = true;
    agent = "reviewer";
    agents.reviewer = {
      description = "Review the current change and report actionable issues.";
      tools = [ "Read" "Grep" "Glob" ];
      prompt = "Review correctness and explain concrete failure cases.";
    };
  };
}
```

这段没有安装 Claude CLI，也没有定义 OS 文件权限。更关键的是，上游实现通过 `files` 写出 `.claude/agents/<name>.md`、`.claude/skills/<name>/SKILL.md`、settings 以及 `.mcp.json`；只离开 shell 不能据此推导配置已经撤销。默认 skill 文件链接到 Nix store，写作迭代可用 `copyMode = "seed"`。参见 [实现源码](https://github.com/cachix/devenv/blob/main/src/modules/integrations/claude.nix) 与 [skill 文件说明](https://devenv.sh/integrations/claude-code/#editing-a-skill-in-place)。

因此，这个集成证明了声明方式可行，却还没有直接满足 Infra 所要求的“进入时生效、离开即失效”。如果以它为实现，需要另行决定工作目录文件的归属、冲突、并发会话与清理方式；这是本次基于实现作出的推论。

[cachix/devenv-ai-agents](https://github.com/cachix/devenv-ai-agents) 是官方文档链接的角色集合。其 [devenv.nix](https://github.com/cachix/devenv-ai-agents/blob/main/devenv.nix) 直接声明 reviewer、architecture、docs、devops、fullstack、QA 与 refactoring 的 tools/prompt。它适合参考 Nix 组合角色的形式，不宜据此声称已解决账号切换、跨 agent 兼容、配置作用域或安全隔离。

## llm-agents.nix：Agent CLI 的供应与版本边界

[numtide/llm-agents.nix](https://github.com/numtide/llm-agents.nix/blob/main/README.md) 提供 Claude Code、Codex、OpenCode 等包、独立 `nix run` 入口及 binary cache，README 标注每日自动更新。消费者仍可用 lock/rev 固定自己实际使用的版本。

它特别说明：直接使用自己的 `packages.<system>` 可保留上游测试的 nixpkgs 组合；把 nixpkgs `follows` 到消费者或使用 `overlays.shared-nixpkgs`，会改变构建所用 nixpkgs 与缓存命中条件。这支持“agent 工具来源有自己的锁定边界”的设计，但不定义角色 prompt、订阅账号或项目权限。安装了 sandbox 包也不会自动把所有 agent 执行放进 sandbox。

## Skills：Nix 可以管理内容与依赖

[Kyure-A/agent-skills-nix](https://github.com/Kyure-A/agent-skills-nix) 支持来源固定、发现与选择 skills、store bundle、Home Manager 目标，以及进入 devShell 时同步项目 skills 的 hook。显式 skill 还能携带 packages，并在生成的说明中提供依赖路径。

这是一条比自己重写多种 agent 安装路径更具体的现成路线。但同步 hook 会写目标目录；这与“只作用于当前进程”的 Env 是不同机制。若要引入，应先检查与各 agent 自行管理 skills 的现有归属是否冲突，以及目标目录所有权、退出后的残留、同时打开两个角色时的覆盖问题。当前 plugin export 也明确限于 skills，并非完整角色/工具/权限运行时。

## 安全隔离必须单独选型

[Anthropic Sandbox Runtime](https://github.com/anthropics/sandbox-runtime) 使用 macOS `sandbox-exec` 或 Linux `bubblewrap` 等系统机制及代理网络过滤，提供 CLI/library，策略约束文件、网络与 socket，作用于进程树。上游仍标注 Beta Research Preview。可将 Nix 提供的 agent/tools 与这种运行器组合，但具体允许路径、模型服务域名、认证和 Nix store/daemon 访问必须另行设计、验收。

[numtide/claudebox](https://github.com/numtide/claudebox) 同样采用平台 sandbox 工具，并通过遮蔽 HOME 来减少无关凭证暴露。其 README 标记 Linux stable、macOS experimental，且明确不承诺安全边界；`~/.claude` 仍是例外。它可以参考启动包装方式，不能拿来证明安全隔离已成立。

本仓库 Env 定义使用的是“配置互不干扰”，安全限制属于另外的运行能力；两者可以组合，但不应把 devShell 或角色工具白名单直接叫作 OS 安全边界。

## 对 Infra 的建议与待验证项

以下是设计建议，尚未实施：

1. 保留 Project 与 Agent 两个组合维度，不为每个 `project × role` 复制完整环境。
2. Agent 的 prompt、skills、CLI 与参数声明仍由对应能力拥有；Env 入口负责组合，避免另起一个重复定义能力的平行树。
3. 第一轮原型先验证一个角色、一个 CLI、一个 Project：角色配置从何处加载、启动进程继承哪个环境、退出后留下什么。
4. 同时测试两个不同角色与两个不同项目，检查进程环境和文件生成是否串扰。直接生成同一路径下的 `.claude` 文件尤其需要注意。
5. 版本重现、账号作用域和文件访问权限分别验收；固定 Nix inputs 不会固定远程模型输出，也不会自动切换付费订阅。

本次证据足以支持优先参考 devenv 官方角色声明与 llm-agents 软件供应；尚不足以选定跨 Claude/Codex/OpenCode 的统一适配层，也未证明当前 Infra 锁定的 devenv 版本包含本文全部选项。
