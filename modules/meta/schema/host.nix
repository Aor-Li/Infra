{ den, lib, ... }:
{
  den.schema.host = {
    # 每台 host 接收其用户 aspect 里的系统层内容（nixos / darwin / os class），例如
    # entity/users/aor 的 authorizedKeys。den 默认把这类内容留在用户侧（denful/den#694），
    # 少了这行，开了 sshd 的 host 会失去全部授权公钥。
    includes = [ den.batteries.user-aspects ];

    # TODO: 工作 / 个人隔离尚未落地。判据：泄漏有真实后果 → 新增 user；整台机器归公司 → 在这里加
    # `ownership`，由它 mkDefault 推导具体开关（如 `useProxy`）；只是某些项目属于公司 → 目录级隔离
    # （git `includeIf` + direnv）。
    options = {
      virt = lib.mkOption {
        type = lib.types.enum [
          "none"
          "vm"
          "wsl"
        ];
        default = "none";
        description = "The virtualization technology the host runs on, named after `systemd-detect-virt` output (`none` means bare metal).";
      };

      distro = lib.mkOption {
        type = lib.types.enum [
          "nixos"
          "darwin"
        ];
        default = "nixos";
        description = "The Linux distribution running on the host device.";
      };

      role = lib.mkOption {
        type = lib.types.enum [
          "desktop"
          "laptop"
          "server"
        ];
      };
    };
  };
}
