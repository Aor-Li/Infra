# 提供：Matt Pocock skills（tdd、code-review、grilling 等），其中个别 skill 换成本目录里的改写版。
#
# 改写版（overrides）：与上游同名的 skill 目录，整个顶替上游那一份。必须同名——grill-with-docs、wayfinder、
# triage、improve-codebase-architecture 都是按名字调用 `domain-modeling` 的，另起名字接不上。
#
#   domain-modeling/  术语与取舍不再写进根目录的 GLOSSARY.md 和 docs/adr/，改为合并成一份「record」，
#                     放到最靠近实现的位置（单文件 → 开头注释；多文件 → 公共目录的描述文件）。
#                     纪律部分（质疑用词、场景推演、三条判据）照抄上游，方便对比。
#
# 上游更新的识别：每个改写版记下它所参照的上游目录的指纹（upstream）。上游那个目录变了、或者不在了，
# 求值就失败并给出新指纹：对比上游与改写版、按需改写之后，把 upstream 换成新值。
# 只盯被顶替的目录本身；调用它的 skill 改了叫法，这里发现不了。
{ inputs, ... }:
{
  flake-file.inputs.matt-pocock-skills = {
    url = "github:mattpocock/skills";
    flake = false;
  };

  den.aspects.ai.skill.matt-pocock.homeManager =
    { lib, ... }:
    let
      overrides = {
        domain-modeling = {
          path = ./domain-modeling;
          upstream = "c1cf38fd901313bbb06faaf28d245810ae290015fe98eb87f6f112912123b09c";
        };
      };

      # 只安装正式的两组；各项保留整个目录。
      upstream = lib.mergeAttrsList (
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

      # 目录的指纹：每个文件的相对路径与内容哈希，按路径顺序拼起来再哈希。
      fingerprint =
        directory:
        builtins.hashString "sha256" (
          lib.concatMapStrings (
            file: "${lib.removePrefix (toString directory) (toString file)}=${builtins.hashFile "sha256" file}\n"
          ) (lib.filesystem.listFilesRecursive directory)
        );
    in
    {
      aor.agent.skills = upstream // lib.mapAttrs (_: override: override.path) overrides;

      assertions = lib.mapAttrsToList (
        name: override:
        let
          current = if upstream ? ${name} then fingerprint upstream.${name} else "不存在";
        in
        {
          assertion = current == override.upstream;
          message = ''
            matt-pocock-skills 的 ${name} 上游有改动，改写版还停在旧的参照上。
              上游：${upstream.${name} or "（已不在 engineering / productivity 里）"}
              改写版：modules/aspects/trait/ai/skill/matt-pocock/${name}/
            对比两边、按需改写之后，把 matt-pocock.nix 里 overrides.${name}.upstream 换成：
              ${current}
          '';
        }
      ) overrides;
    };
}
