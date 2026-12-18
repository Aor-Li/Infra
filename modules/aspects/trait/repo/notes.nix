# 提供：本机的 Notes 常驻仓——它的路径登记、deploy key，以及 `infra repo` 对它的查看与补齐。
#
# 由实体显式 include，并且必须声明权限（access 没有默认值，漏写求值失败）：
#
#   den.aspects.<Host>.includes = [ den.aspects.repo.notes ];
#   den.hosts.<system>.<Host>.settings.repo.notes.access = "rw";
#
# 怎么选权限：有 Obsidian 并登录了 Sync 的机器才可写（Sync 由桌面端连，或由无界面客户端常驻，见
# trait/service/sync/obsidian.nix），其余只读。Notes 的内容归 Obsidian Sync 所有，
# git 只是账本（纪律写在 Notes 仓内：00-System/Agents/specs/devices.md、99-Resource/.spec/spec.md）。
# 在没有 Sync 的机器上改动并推送，回到有 Obsidian 的机器后，工作区显示为「把那次改动改回去」，下一次
# 提交会静默撤销它。所以没有 Obsidian 的机器只读；这类机器上也没有 99-Resource/ 与
# 70-Artifact/Attachments/（不入 git，只由 Sync 传输），依赖 Notes 的工具不能假设它们存在。
#
# 同步由谁负责随权限而定：可写 = 仓内自管（obsidian-git 的 pull 是 reset 方式，提交必须
# pull → commit → push 一气呵成，`infra` 插手只会破坏纪律，所以只查看）；只读 = git（没有本地改动，
# 快进总是安全）。
#
# 凭据：Notes 是私有仓，用 deploy key，不用 `gh auth login`——后者的令牌覆盖整个账号。GitHub 上登记
# 只读、读写两把，实体按权限只声明并解密其中一把，只读那把由 GitHub 强制不可推送。补齐程序把钥匙写进
# 该仓自己的 core.sshCommand，远端地址保持标准写法。
#   局限：两把私钥都在同目录的 notes-secrets.yaml 里，用同一把 age 公钥加密。「只读实体拿不到读写
#   钥匙」靠的是它不声明，不是密码学隔离——持有 age 私钥的机器都解得开。要真正隔离，得给只读机器单独
#   的 age 密钥并把两把钥匙拆成两个密文文件。
#
# 公钥（登记在 GitHub 的 Aor-Li/Notes → Settings → Deploy keys；读写那把勾选 Allow write access）：
#   rw  ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH12+I/zRCRgmEzgOL9ZHuNIKBvErzHL2DrKWDHlSBed notes-deploy-rw
#   ro  ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJYjjKMklpwj/Noj/k3JlV8WpnBS6iOD7gS4OqyIcpS3 notes-deploy-ro
# 轮换：ssh-keygen 生成新密钥对，用 sops 替换 notes-secrets.yaml 里对应的字段（编辑方式见
# trait/security/secrets/README.md），替换上面的公钥与 GitHub 上的登记，然后各机器 switch。
{ den, lib, ... }:
{
  den.aspects.repo.notes = {
    includes = [ den.aspects.security.secrets ];

    settings = {
      access = lib.mkOption {
        type = lib.types.enum [
          "rw"
          "ro"
        ];
        description = "本实体对 Notes 的权限：rw = 可写（有 Obsidian 并登录 Sync），ro = 只读。必填。";
      };
      path = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Notes 的绝对路径；null = <托管仓根目录>/Notes。";
      };
    };

    homeManager =
      { config, settings, ... }:
      let
        inherit (settings.repo.notes) access path;
        home = config.home.homeDirectory;
        keyFile = "${home}/.ssh/notes_deploy_ed25519";
        legacyPath = "${home}/Notes";
        target = config.aor.repo.residents.Notes.path;
      in
      {
        # 固定路径（而非 sops 默认的运行时目录）：它被写进仓的 git 配置，重启后也要在原处。
        sops.secrets."repo/notes/deploy-key" = {
          sopsFile = ./notes-secrets.yaml;
          key = access;
          mode = "0400";
          path = keyFile;
        };

        aor.repo.residents.Notes = {
          url = "git@github.com:Aor-Li/Notes.git";
          inherit access keyFile legacyPath;
          sync = if access == "rw" then "self" else "git";

          migration = [
            "退出 Obsidian"
            "mkdir -p ${config.lib.repo.base} && mv ${legacyPath} ${target}"
            "在 Obsidian 里以新路径重新打开 vault，确认 Sync 仍然连着、没有开始重新下载"
            "再运行一次 infra repo ensure，让它改用 deploy key"
          ];
        }
        // lib.optionalAttrs (path != null) { inherit path; };
      };
  };
}
