# 关掉它你会失去：所有 agent 程序本体与各自的私有配置。
#
# Harness：agent 程序本体（claude、codex 等）。一个 harness 一个叶子。
# 「Agent」一词留给「一个 Role 跑在一个 Harness 上的结果」，不用来指程序。
{ den, ... }:
{
  den.aspects.ai.harness.includes = [
    den.aspects.ai.harness.antigravity
    den.aspects.ai.harness.claude
    den.aspects.ai.harness.codex
    den.aspects.ai.harness.opencode
    den.aspects.ai.harness.pi
  ];
}
