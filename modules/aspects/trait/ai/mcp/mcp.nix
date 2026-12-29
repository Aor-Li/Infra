# 提供：装进各 harness 的 MCP server——在这里统一声明，各 harness 只把它们渲染成自己的配置。
#
# 问：哪个 MCP server？一个 server 一个叶子。
#   todoist.nix  Todoist 官方 MCP（本地版）；任务管理以 Todoist 为准的整体设计与迁移计划也写在那里
#
# 不在这里汇总 includes：server 带着凭据，发到哪些机器由 entity 显式 include 叶子决定。
#
# ── 设计（还没实现，计划见 todoist.nix）────────────────────────────────────────────────────────
#
# 仿照 ../skill/skill.nix：这一层声明一张表 aor.agent.mcp（按 server 名索引），叶子往里登记，harness 原样
# 渲染，所以同一个 server 在各 harness 上是同一份定义；别的 trait 以后也可以往里加，不必知道本机有哪些
# harness。每项至少要有：启动命令与参数（stdio）、要注入的环境变量，以及「值从哪个文件读」的凭据项——
# 凭据是 sops 解出来的文件，不能进 nix store，所以表里放的是文件路径，由启动包装脚本在运行时读出再 exec。
#
# harness 一侧不接管手工维护的配置文件（见 ../ai.nix 开头）：Claude 用 personal plugin 带 .mcp.json，
# Codex 把 mcp_servers 合并进 config.toml——两处现成的写法分别在 ../harness/claude/claude.nix 与
# ../harness/codex/codex.nix 的 program-status 插件那里。
#
# TODO: 声明 aor.agent.mcp 这张表（den.aspects.ai.mcp.homeManager 的 option），类型按上面的字段定。
# TODO: Claude 与 Codex 两个 harness 各自渲染这张表；表为空时不产生任何配置。其余 harness（opencode、pi、
#   antigravity）先不接，用到再加。
# TODO: 受管 Run 是否带上 MCP、按 Role 开关还是全开，等 todoist.nix 的「agent 认领与推进任务」定了再决定；
#   定之前受管 Run 的启动说明不动。
{ }
