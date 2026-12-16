# 关掉它你会失去：Infra 在托管仓里的登记——`infra repo` 不再查看、同步、补齐本仓。
# （关不掉路径本身：`config.lib.repo` 由基线提供，见 aspects/default/home.nix。）
#
# 权限固定为可写、由 git 同步，实体不声明：它在所有实体上取同一个值，不做成每台机器必填的参数。
# 推送用各机器上已有的 GitHub 密钥，这里不为 Infra 分发凭据（Infra 是公开仓，拉取不需要凭据）。
# 将来出现第一台需要只读的机器时，再照 notes.nix 的做法改成由实体声明。
{
  den.aspects.repo.infra.homeManager =
    { config, ... }:
    let
      inherit (config.lib) entity repo;
      legacyPath = "${config.home.homeDirectory}/Infra";
    in
    {
      aor.repo.residents.Infra = {
        path = repo.root;
        url = "git@github.com:Aor-Li/Infra.git";
        access = "rw";
        sync = "git";

        inherit legacyPath;
        # 第 1、2 步之间，链回工作区的配置（编辑器、桌面外壳等的 out-of-store symlink）短暂悬空。
        migration = [
          "关掉正在使用本仓的编辑器与 agent 会话"
          "mkdir -p ${repo.base} && mv ${legacyPath} ${repo.root}"
          "从新位置 switch 一次（此时 nh 的变量还指向旧位置，要写全）：nh ${entity.kind} switch ${repo.root}#${entity.name}"
          "按绝对路径记录状态的程序（编辑器的最近项目、agent 的按项目记忆目录）各自改到新路径"
        ];
      };
    };
}
