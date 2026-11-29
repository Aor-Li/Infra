# 关掉它你会失去：NetworkManager——Wi-Fi / 有线的联网与自动重连（nmcli / nmtui）。
{ lib, ... }:
{
  den.aspects.network.core = {

    settings = {
      wifiPowerSave = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Wi-Fi 网卡的省电模式。默认开（笔记本靠它省电）。省电时网卡在 beacon 间隔里休眠，
          收包要等到下一次唤醒，局域网单跳 RTT 会抖到 40–160ms；走 Wi-Fi 又要低延迟的机器
          （Sunshine 串流主机等）关掉。
        '';
      };
    };

    # 静态 attrset，host 在 class 层要。WSL 的网络由宿主 Windows 提供，不需要也不应该跑 NetworkManager。
    nixos =
      { host, settings, ... }:
      lib.mkIf (host.virt != "wsl") {
        networking.networkmanager.enable = lib.mkDefault true;
        networking.networkmanager.wifi.powersave = lib.mkIf (!settings.network.core.wifiPowerSave) false;
      };
  };
}
