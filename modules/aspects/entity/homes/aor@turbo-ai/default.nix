# Turbo AI 集群 Ubuntu 节点上的 standalone home（den.homes."aor@turbo-ai"）。
#
# 它没有 den host，host 侧的 includes / host-aspects 到不了这里；den 会把 host 限定的
# 用户 aspect `den.aspects."aor@turbo-ai"` 叠加在 `den.aspects.aor` 之上应用，个体差异写在这。
#
# 目前只在 dgx0020 上 switch（2026-11-30 随 dgx0030 清退迁来）。turbo-ai 是配置名，不改系统 hostname；使用时显式传
# --flake .#aor@turbo-ai。其他节点需要不同配置时，再拆独立 home。
#
# settings 必须填在实体路径 den.homes.… 上，而不是 den.aspects."aor@turbo-ai".settings
# （那只是声明槽，见 meta/aspect-settings/_lib/lint.nix）。
{ den, ... }:
{
  den.homes.x86_64-linux."aor@turbo-ai" = {
    email = "liyifeng@philoai.com";
    # ~/repos 指向集群共享盘，Infra 工作树和只读笔记副本留在本机。
    repoRoot = "/home/aor/Infra";

    settings = {
      repo.notes = {
        access = "ro";
        path = "/home/aor/Notes";
      };
      ai.automation.sharedPaths = [ "/nfs" ];
      ai.automation.sharedAccounts = "/nfs/aor/.infra/agent/accounts";
      ai.instructions.sharedDirectory = "/nfs/aor/.infra/agent/instructions";

      # 服务器用途，不要 Music / Videos / Public 这些 XDG 用户目录
      system.xdg.userDirs = false;

      # 集群账号没有 chsh 权限，登录 shell 只能是 bash：交互式 bash 末尾 exec 进 fish
      dev.shell.execFish = true;

      cli.hardware = {
        # 查询范围：dgx0001 … dgx0031 里当前能 ssh 上的 13 台（2026-12-03 逐台探测），其余 18 台已拒绝登录。
        # 逐台写明，不用区间推导；机器增减时改这里。
        hosts = [
          "dgx0001"
          "dgx0010"
          "dgx0012"
          "dgx0014"
          "dgx0015"
          "dgx0016"
          "dgx0018"
          "dgx0019"
          "dgx0020"
          "dgx0021"
          "dgx0025"
          "dgx0028"
          "dgx0031"
        ];
        arenaRegistry = "/nfs/aor/arena/registry";
      };
    };
  };

  den.aspects."aor@turbo-ai".includes = [
    den.aspects.ai.instructions
    den.aspects.repo.notes
    den.aspects.dev.tool.harbor
    # 常驻个人 Rex server，Mac 端经 SSH 隧道连入（见 multiplexer/rex.nix）
    den.aspects.dev.shell.multiplexer.rex
  ];
}
