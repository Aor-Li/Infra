# 关掉它你会失去：Moonlight 客户端，无法连 Sunshine 主机（service/remote/sunshine）的远程桌面。
{
  den.aspects.app.remote.moonlight = {
    darwin = {
      homebrew.casks = [ "moonlight" ];
    };

    homeManager =
      { lib, pkgs, ... }:
      lib.mkMerge [
        (lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
          home.packages = [ pkgs.moonlight-qt ];
        })

        # 串流参数。键名与默认值见 moonlight-qt 的 app/settings/streamingpreferences.cpp。
        # 同一个 plist 里还存着配对状态（hosts.* / uniqueid / 客户端证书）；HM 用 `defaults import`
        # 按键合并写入，只覆盖这里列出的键，不会清掉配对。每次 switch 都会改回这里的值，
        # 在 GUI 里改的同名设置会被覆盖。
        (lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
          targets.darwin.defaults."com.moonlight-stream.Moonlight" = {
            # 默认 1920×1080：Sunshine 先把主机画面缩小，Mac 再放大，文字全糊。
            # 和主机（Tobimune 假负载上的自定义模式，见其 entity）分辨率对齐，两端都不缩放；
            # 16:10 正好填满 Mac 全屏时刘海下方的区域。
            width = 3200;
            height = 2000;
            fps = 60;
            # 默认按分辨率算出的码率压桌面文字明显不够；单位 kbps。
            # 1440p 时用 50 Mbps，按像素数放大到约 80 Mbps
            bitrate = 80000;
            # 否则在 GUI 里动一下分辨率 / 帧率，码率就被重算回默认值
            autoadjustbitrate = false;
            # 主机只经 Tailscale 访问（Sunshine 只在 tailscale0 放行，见 service/remote/sunshine.nix），
            # 主机在添加时手填 Tailscale 地址。开着 mDNS 时 Moonlight 会先轮询局域网 IPv4 / IPv6 地址，
            # 被防火墙丢弃后各等 6s 左右超时，期间主机显示离线、点击只会发 WoL。
            mdns = false;
          };
        })
      ];
  };
}
