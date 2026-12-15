# 关掉它你会失去：`infra entity`——把一个 entity 部署到一台新机器上的流程，以及它的 flake 应用入口
# `nix run github:Aor-Li/Infra#deploy`。已部署的机器不受影响。
#
# 领域叫 entity：被部署的对象在本仓术语里就是 entity（host 或 standalone home），standalone home 不是
# host，所以不叫 host。不依赖其他 trait 的能力，流程程序与发起端动作都住在这里。
#
# 三种送达方式是同一个流程的三条途径，流程程序只有一个（deploy.py）：
#   方式 1  目标可远程访问          `infra entity deploy <配置名> <ssh 目标>`：发起端检查本地 Infra 已提交并
#                                   已推送，经 ssh 复制 age 私钥，在目标上以不提问的方式运行流程并回传每步结果。
#   方式 2  目标有网络、不可远程    在目标上 `nix run github:Aor-Li/Infra#deploy -- <配置名>`（nix.conf 还没有
#                                   flakes 时用 scripts/bootstrap.sh，它注入设置后转调这里）。
#   方式 3  目标无网络、不可远程    待办，未实现：在已有 Infra 的机器上把仓与构建产物打包到 U 盘。
#                                   推迟的原因：打包和构建必须在与目标同架构的机器上做（Mac 不能为 x86_64 Linux
#                                   构建），离线时 macOS 的 Homebrew 软件装不了。「发起端构建后推送产物」同理推迟。
#                                   留出的扩展点是「来源」：流程里取得 Infra 与构建产物的那两步（clone、switch 的
#                                   构建）换成从本地介质取，其余步骤不变。
#
# 流程（目标机器上，每步失败即停并说明原因）：
#   1. 检查前提：实体在这份 Infra 里（要先在别处写好并推送）、平台对得上、age 私钥在
#      ~/.config/sops/age/keys.txt。不安装 nix——各平台装法差别太大。
#   2. 比对 home 目录：实体声明的值与实际 $HOME 不一致就停下，指出该改哪里。不在求值时读 $HOME
#      （理由见 meta/schema/identity.nix）。
#   3. 取得 Infra：用公开地址 clone 到实体声明的位置；已存在就沿用。
#   4. 首次 switch。darwin 与 standalone home 先构建出本仓锁定的那一版再运行它自带的切换程序。
#   5. 调用常驻仓的补齐程序（trait/repo），clone 其余常驻仓。
#   6. 打印只能由人完成的事（Obsidian 登录 Sync、登记 GitHub 密钥等）。
#
# 实体声明在 clone 之前就要读（第 1、2 步），所以读的是流程程序自己所属的那份 Infra：flake 输出
# `entityFacts.<配置名>` 把部署要用的事实（种类、各用户的 home 与 Infra 位置、常驻仓、补齐程序）从配置里
# 摘出来，程序用 `nix eval` 取。这样也不需要「先 clone 到默认位置、再按声明搬过去」那一步。
#
# 形态：默认交互（省略配置名时列出来选，switch 前确认），是逐步提问而不是全屏界面——流程是线性的，
# 中途还要让 sudo 与 git 直接使用终端。每个交互项有等价的命令行参数（配置名、--yes）；--json 时不提问，
# 标准输出每步一行 JSON，退出码非零表示有一步失败，供方式 1 与 agent 使用。
#
# 新机器的 nix 设置：还没 switch 过的机器没有 nix.conf，流程程序给自己启动的 nix 注入下面的 nixConfig
# （内容对应 trait/nix/conf.nix）。scripts/bootstrap.sh 里另有一份——它在 nix 能用之前运行，读不到这里，
# 改一处时两处一起改。
{
  config,
  inputs,
  lib,
  ...
}:
let
  infraUrl = "https://github.com/Aor-Li/Infra.git";
  infraFlake = "github:Aor-Li/Infra";

  nixConfig = ''
    experimental-features = nix-command flakes
    substituters = https://mirror.sjtu.edu.cn/nix-channels/store https://mirrors.ustc.edu.cn/nix-channels/store https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store https://nix-community.cachix.org https://cache.nixos.org/
    extra-trusted-public-keys = cuda-maintainers.cachix.org-1:0dq3bujKpuEPMCX6U4WylrUDZ9JyUG0VpVZa7CNfq5E= nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=
  '';

  deploy =
    pkgs:
    pkgs.writers.writePython3Bin "deploy"
      {
        # 排在 PATH 之后：平时用机器上自己的 git / ssh / nix，只在没有 git 时兜底（新机器常见）
        makeWrapperArgs = [
          "--suffix"
          "PATH"
          ":"
          (lib.makeBinPath [ pkgs.git ])
        ];
        flakeIgnore = [ "E501" ];
      }
      (
        builtins.replaceStrings
          [
            "@self@"
            "@infraUrl@"
            "@infraFlake@"
            "@nixConfig@"
          ]
          [
            "${inputs.self}"
            infraUrl
            infraFlake
            (lib.removeSuffix "\n" nixConfig)
          ]
          (builtins.readFile ./deploy.py)
      );

  # 一个用户在一份配置里与部署有关的事实
  userFacts =
    hm:
    let
      repo = hm.aor.control.repo or null;
    in
    {
      home = hm.home.homeDirectory;
      infra = hm.lib.repo.root;
      ensure = if repo == null then null else builtins.unsafeDiscardStringContext repo.ensure;
      residents =
        if repo == null then
          [ ]
        else
          map (r: {
            inherit (r)
              name
              path
              access
              sync
              ;
          }) repo.residents;
    };
  hostFacts = kind: c: {
    inherit kind;
    users = lib.mapAttrs (_: userFacts) c.config.home-manager.users;
  };
  homeFacts = c: {
    kind = "home";
    users.${c.config.home.username} = userFacts c.config;
  };
in
{
  flake.entityFacts =
    lib.mapAttrs (_: hostFacts "nixos") (config.flake.nixosConfigurations or { })
    // lib.mapAttrs (_: hostFacts "darwin") (config.flake.darwinConfigurations or { })
    // lib.mapAttrs (_: homeFacts) (config.flake.homeConfigurations or { });

  perSystem =
    { pkgs, ... }:
    {
      packages.deploy = deploy pkgs;
      apps.deploy = {
        type = "app";
        program = lib.getExe (deploy pkgs);
        meta.description = "把一个 entity 部署到这台机器上";
      };
    };

  den.aspects.cli.entity.homeManager =
    { config, pkgs, ... }:
    {
      aor.cli.domains.entity = {
        about = "实体：把一份配置部署到一台机器上";
        actions = [
          {
            name = "deploy";
            about = "经 ssh 部署：<配置名> <ssh 目标>；要求本地 Infra 已提交并已推送，--json 输出每步结果";
            run = [
              (lib.getExe (deploy pkgs))
              "send"
              config.lib.repo.root
            ];
            complete = lib.attrNames inputs.self.entityFacts;
          }
        ];
      };
    };
}
