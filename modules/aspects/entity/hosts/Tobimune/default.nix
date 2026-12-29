# mini-pc：常驻的 server（sshd、永不休眠、开机自动登录），无头运行：放在路由器旁走网线，
# HDMI 接假负载，niri 桌面只经 Sunshine 供 Mac 上的 Moonlight 远程访问（仅 Tailscale）。
#
# host 上的 include 一次喂两侧，见 Enten/default.nix。
#
# 硬件：AOOSTAR，Intel i9-13900H（Iris Xe 核显）/ 32G / Crucial P3 1TB NVMe，板载 Wi-Fi + 蓝牙。
# 下面取自实机 `nixos-generate-config --show-hardware-config`，文件系统改用 label
# 引用（与安装时的分区约定一致：boot / nixos / swap）。
{ den, ... }:
{
  den.hosts.x86_64-linux.Tobimune = {
    virt = "none";
    distro = "nixos";
    role = "server";
    users.aor = { };

    settings = {
      system.power.sleep.neverSleep = true;
      # Sunshine 只能抓已登录的图形会话：重启后直接进 niri，远程桌面不用先 ssh 进去登录
      desktop.session.display-manager.autoLogin = true;
      # 不设 system.fonts.subpixel：画面只经串流观看，4:2:0 色度抽样会把子像素抗锯齿变成彩边
      # Notes：由无界面 Obsidian Sync 常驻同步，可写（判据见 trait/repo/notes.nix）
      repo.notes.access = "rw";
    };
  };

  # HDMI 假负载的 EDID 只有 16:9 模式，且默认挑 3840×2160@24（串流被限在 24fps）。
  # 用自定义模式换成 MBP16 全屏（刘海下方）区域的物理像素 3456×2160（16:10），Moonlight 不加黑边、不缩放；
  # 缩放 1.35 下逻辑尺寸正好 2560×1600，界面大小与之前 1440p 显示器相当。
  # 分辨率要与 trait/app/remote/moonlight.nix 的 width / height 一致，两端都不缩放。
  # 不用 `mode custom=true`：niri 按普通 CVT 生成时序，像素时钟 642 MHz 超过 HDMI 2.0 的 600 MHz，
  # 驱动拒绝后静默留在 EDID 首选的 3840×2160@24。改写 CVT 缩减消隐时序（`cvt -r 3456 2160 60`，481.75 MHz）。
  # 核对实际模式：`niri msg outputs` 的 Current mode 应为 3456x2160 @ 59.958 Hz。
  # 按接口名匹配：换一个假负载不用改。
  den.aspects.Tobimune.homeManager.xdg.configFile."niri/host.kdl".text = ''
    output "HDMI-A-2" {
        modeline 481.75 3456 3504 3536 3616 2160 2163 2169 2222 "+hsync" "-vsync"
        scale 1.35
    }
  '';

  den.aspects.Tobimune.includes = [
    den.aspects.repo.notes
    den.aspects.network.vpn.tailscale
    den.aspects.system.hardware.audio
    den.aspects.system.hardware.bluetooth
    den.aspects.desktop
    den.aspects.app
    den.aspects.service.remote.sunshine
    # 无界面 Obsidian Sync：agent 在这台上就地读写 Notes 靠它传出去；查看与暂停用 `infra service`
    den.aspects.service.sync.obsidian
    den.aspects.ai.mcp.todoist
  ];

  den.aspects.Tobimune.nixos =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      boot.initrd.availableKernelModules = [
        "xhci_pci"
        "thunderbolt"
        "ahci"
        "nvme"
        "usbhid"
        "usb_storage"
        "sd_mod"
      ];
      boot.kernelModules = [ "kvm-intel" ];

      hardware.enableRedistributableFirmware = true;
      hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

      # Iris Xe 的 VA-API 驱动：浏览器 / 播放器的视频硬解
      hardware.graphics.extraPackages = [ pkgs.intel-media-driver ];

      fileSystems."/" = {
        device = "/dev/disk/by-label/nixos";
        fsType = "ext4";
      };

      fileSystems."/boot" = {
        device = "/dev/disk/by-label/boot";
        fsType = "vfat";
        options = [
          "fmask=0077"
          "dmask=0077"
        ];
      };

      swapDevices = [ { device = "/dev/disk/by-label/swap"; } ];
    };
}
