# 关掉它你会失去：装进各 harness 的 skill——来源在这里统一锁定，各 harness 只把它们装到自己的目录。
#
# 问：哪个来源？一个来源一个叶子。
#
# 来源往 aor.agent.skills 里加条目，harness 原样安装（见 ../harness/ 各叶子的 skills），所以同一个 skill 在
# 各 harness 上是同一份内容。别的 trait 自带的 skill 也加到这里（如 trait/cli/hardware 的 gpu-wait），
# 不必知道本机有哪些 harness。
# Playbook 不走这里：它只叠加给有委派权的受管 Run，由 harness 打成插件（见 ../automation/automation.nix）。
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
