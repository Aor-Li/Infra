# mini-pc：常驻的 server（sshd、永不休眠、开机自动登录），同时接显示器当 niri 桌面用，
# 并经 Sunshine 供 Mac 上的 Moonlight 远程访问（仅 Tailscale）。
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
      # 没接网线、走 Wi-Fi 做串流主机：省电模式让到同网段 Mac 的 RTT 抖到 40–160ms
      network.core.wifiPowerSave = false;
      # LG UltraGear 1440p IPS（约 100 PPI），灰度抗锯齿下文字发虚
      system.fonts.subpixel = "rgb";
    };
  };

  den.aspects.Tobimune.includes = [
    den.aspects.network.vpn.tailscale
    den.aspects.system.hardware.audio
    den.aspects.system.hardware.bluetooth
    den.aspects.desktop
    den.aspects.app
    den.aspects.service.remote.sunshine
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
