# 提供：本机的 Notes 由官方无界面客户端常驻同步到 Obsidian Sync 的远程库，不依赖桌面 Obsidian 进程。
#
# 给在后台或由 agent 读写 Notes 的场景用（如 agent 在那台机器上就地写 Task 笔记）：没有常驻的 Sync，
# 读到的是旧笔记，写下的改动也传不出去。哪些机器 include 了它见仓库根 README.md 的设备表。用的是 nixpkgs
# 的 obsidian-headless（命令 `ob`，公测中，需要 Sync 订阅）。nixos 一侧给用户开 linger：图形会话不在时
# （只有 ssh 进来的 agent）Sync 照常运行。
#
# 官方文档要求同一台设备上桌面端的 Sync 与无界面 Sync 只用其一，同时开会产生数据冲突。所以 include 了
# 本 aspect 的机器上，Notes 常驻仓只由无界面 Sync 维护，桌面 Obsidian 照常打开这个目录，但不连接远程库。
# WARN: 桌面端「不连接远程库」是手工状态，nix 管不到；哪天在桌面端重新连上就是两个客户端同步同一个目录。
#
# 首次接入（每台机器一次，交互式，nix 不代做）：
#
#   1. 桌面 Obsidian 连着远程库的话：设置 → Sync → 断开远程库（Disconnect）。不要去关 Sync 核心插件——
#      「核心插件的启用情况」是跨电脑同步的（Notes 的 00-System/Agents/specs/devices.md），关掉可能传到
#      别的电脑。从没在桌面端打开过这个库的机器（Tobimune 接入时就是）跳过这一步。
#   2. ob login                                                  邮箱、密码、两步验证码
#   3. ob sync-list-remote                                       找到 Notes 对应的远程库
#   4. ob sync-setup --vault <远程库> --path <Notes 路径> --device-name <本机名>-headless
#                                                                会问端到端加密的密码
#   5. ob sync-config --path <Notes 路径> --configs "" --mode mirror-remote
#                                                                不同步 .obsidian 配置，理由见下
#   6. ob sync --path <Notes 路径>                               跑到 Fully synced；中途 Disconnected 就重跑
#   7. ob sync-config --path <Notes 路径> --mode bidirectional
#   8. infra service start obsidian，再 infra service status obsidian 看它连上了
#
# 第 5–7 步先让远程库单向覆盖本地一次：接入前本地通常是一份落后的 git 检出，直接双向同步会把旧内容
# 按「合并」并进新笔记。第 6 步没跑完之前不要做第 7 步。mirror-remote 不动点目录（.git、.spec、.scratch）；
# 跑完后 git 把下载到的内容看成未提交改动，用 `git fetch && git reset origin/main` 只挪指针来对齐，
# 再 `git checkout --` 取回点目录里 Sync 不管的文件。
#
# 登录凭据与远程库的密钥由 `ob` 存在 ~/.config/obsidian-headless/（auth_token 与 sync/），不进 sops：
# 登录要交互输入两步验证码，token 本来就得在本机生成；放 sops 只是多一处要轮换的副本。代价是重装这台
# 机器后要重做上面的步骤。没登录时单元不启动（ConditionPathExists）。
#
# 不同步 .obsidian 配置：无界面客户端默认会同步一组配置类别，而本库各设备同步哪些配置是登记过的
# （devices.md 的表）。这台机器上桌面端已经不连远程库，配置由 git 带过来就够，无界面客户端只管笔记。
# TODO: 第 1 步在连过桌面端 Sync 的机器上还没做过：到时实测它不会把「Sync 已断开」传到别的电脑，并在
#   Notes 的 devices.md 登记这一例外。
#
# 健康的判据只有「单元在运行」：`ob sync --continuous` 断线后自己重连，进程退出由 systemd 重启。
# 它连着但卡住不传的情况这里看不出来，`ob sync-status --path <Notes 路径>` 可以人工看。
{ den, lib, ... }:
{
  den.aspects.service.sync.obsidian = {
    includes = [ den.aspects.service.sync ];

    nixos =
      { host, ... }:
      {
        users.users = lib.genAttrs (lib.attrNames host.users) (_: {
          linger = true;
        });
      };

    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        hasNotes = config.aor.repo.residents ? Notes;
        notes = config.aor.repo.residents.Notes;
        pauseFile = "${config.xdg.stateHome}/infra/obsidian-sync/paused";
        ob = lib.getExe' pkgs.obsidian-headless "ob";
      in
      {
        assertions = [
          {
            assertion = hasNotes && notes.access == "rw";
            message = "service.sync.obsidian 同步的是 Notes：本实体需要 include repo.notes 并声明 access = \"rw\"。";
          }
        ];

        # 首次接入的那几步要用它
        home.packages = [ pkgs.obsidian-headless ];

        systemd.user.services.obsidian-sync = {
          Unit = {
            Description = "Notes 的无界面 Obsidian Sync";
            ConditionPathExists = [
              "!${pauseFile}"
              "${config.xdg.configHome}/obsidian-headless/auth_token"
              notes.path
            ];
          };
          Service = {
            ExecStart = "${ob} sync --continuous --path ${lib.escapeShellArg notes.path}";
            Restart = "always";
            RestartSec = 30;
          };
          Install.WantedBy = [ "default.target" ];
        };

        aor.control.service.obsidian = {
          about = "Notes 的无界面 Obsidian Sync（与远程库保持同步）";
          unit = "obsidian-sync.service";
          inherit pauseFile;
        };
      };
  };
}
