# 关掉它你会失去：进入 Env 的能力——devenv 本体、目录激活的 hook，以及把代码仓绑定到 Project 的命令。
#
# 问：Env 的哪一部分？
#   runtime/  把 Env 激活出来的工具与命令
#   project/  一个代码仓一个 Project
#   agent/    （待实现）组合 harness、Role 与资产，不重复定义 AI 能力
#
# Env（环境）：由 Runtime 激活的能力组合。开发环境（DevEnv）按 Project 绑定工程目录；
# Agent 环境（AgentEnv，待实现）按进程组合 harness、Role 与资产，两者独立构建、执行时组合。
# 选择 Role 不改变工程绑定；普通 claude/codex 与不带 Role 的 chat 使用日常配置。
# AgentEnv 和托管会话的实现设计见 docs/adr/0003-managed-agent-execution.md。
# 同时满足三条才算 Env：
#
#   1. 定义与 entity 无关，取值可以随 entity 变。一个 Env 由什么组成，在所有机器上相同；它声明自己
#      需要哪些参数（如使用哪个账号），由 entity 填值，部分参数的默认值可来自 entity 已有的属性。
#      entity 不增删 Env 的组成，也不控制某个 Env 是否可用。
#   2. 进入时生效、离开即失效，不改变 home 的常驻状态。
#   3. 自身不定义能力，只组合。能力定义在各自的 trait 里（trait/dev/…、trait/ai/…），「常驻还是按需」
#      是能力的一个跨切面维度：开发能力按需的一面写在 devenv class；AgentEnv 不要求另建 devenv shell。
#
# 这里的「隔离」指配置互不干扰，不是安全边界。常驻的隔离（单独的 user、长期运行的容器或 VM）不是 Env。
# 避免用 sandbox、workspace、context、scope 称呼它。
#
# Runtime（运行时）：把 Env 实现并激活出来的工具，及它提供的命令。开发环境目前使用 devenv。
# Project（项目）：开发环境的具名组合，见 project/project.nix。
# Role（角色）：与 harness 无关的职责、指令与 skill 需求，见 trait/ai/ai.nix；尚未实现。
#
# entity 通过 include 本 aspect 获得进入 Env 的能力。devenv 求值时没有 host，Env 需要 entity 参数时
# 由这里的 homeManager class 把参数写成文件、Env 求值时读取（devenv 默认允许读项目外的绝对路径）；
# 目前还没有任何 Env 需要参数，这座桥尚未建。
{ den, ... }:
{
  den.aspects.env.includes = [ den.aspects.env.runtime ];
}
