# 提供：装进各 harness 的 skill——来源在这里统一锁定，各 harness 只把它们装到自己的目录。
#
# 问：哪个来源？一个来源一个叶子。
#
# 各来源通过 aor.agent.skills 统一分发，harness 原样安装（见 ../harness/ 各叶子的 skills）。
# Infra 自有能力的配套 skill 跟随提供能力的 trait 维护，提供方无需知道本机有哪些 harness。
#
# 配套 skill 只写需要 agent 判断的领域知识、选择依据和操作流程，例如何时调用哪个命令、
# 如何根据结果决定下一步。参数查命令的 `--help`，机器列表等环境事实通过 CLI 查询，
# 避免在 skill 里维护副本。必须执行的校验和互斥由程序保证。调用方式见 ../../cli/cli.nix。
#
# skill 从来源到被某个 Role 使用，经过三层，每层只对上一层的产物做改动：
#   Origin         来源的原文，锁在 flake input 里（或别的 trait 自带的那一份）。
#   Adapted        本机所有 harness、所有对话都拿到的那一份，即 aor.agent.skills。对 Origin 的改写发生在
#                  这一层、写在来源自己的叶子里（如 matt-pocock/ 的同名改写版），日常的 claude / codex 也吃到。
#   Role-Specific  受管 Run 里按 Role 叠加的定制（Role 的说明，以及它用 skills 字段点名的 skill），只对那次 Run
#                  生效。它把 Adapted 当作不可改的输入，见 ../role/role.nix。
# 判断一处定制属于哪层：所有对话都该如此 → Adapted；只有某个 Role 需要 → Role-Specific。
{ den, ... }:
{
  den.aspects.ai.skill = {
    includes = [ den.aspects.ai.skill.matt-pocock ];

    homeManager =
      { lib, ... }:
      {
        options.aor.agent.skills = lib.mkOption {
          default = { };
          description = "装进每个 harness 的 skill，按名字索引。值是含 SKILL.md 的目录（连同脚本和参考资料整个安装），或 SKILL.md 的正文。";
          # 与 home-manager 里 programs.claude-code.skills、programs.codex.skills 的类型一致，原样传过去。
          type = lib.types.attrsOf (lib.types.either lib.types.lines lib.types.path);
        };
      };
  };
}
