# 关掉它你会失去：Matt Pocock skills（tdd、code-review、grilling 等）。
{ inputs, ... }:
{
  flake-file.inputs.matt-pocock-skills = {
    url = "github:mattpocock/skills";
    flake = false;
  };

  den.aspects.ai.skill.matt-pocock.homeManager =
    { lib, ... }:
    {
      # 只安装正式的两组；各项保留整个目录。
      aor.agent.skills = lib.mergeAttrsList (
        map
          (
            group:
            let
              directory = inputs.matt-pocock-skills.outPath + "/skills/${group}";
            in
            lib.mapAttrs (name: _: directory + "/${name}") (
              lib.filterAttrs (
                name: type: type == "directory" && builtins.pathExists (directory + "/${name}/SKILL.md")
              ) (builtins.readDir directory)
            )
          )
          [
            "engineering"
            "productivity"
          ]
      );
    };
}
