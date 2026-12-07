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
            # 和主机（Tobimune 假负载上的自定义模式，见其 entity）分辨率对齐，两端都不缩放：
            # 3456×2160 正是 MBP16 全屏时刘海下方区域的物理像素，画面 1:1 显示。
            width = 3456;
            height = 2160;
            fps = 60;
            # 默认按分辨率算出的码率压桌面文字明显不够；单位 kbps。
            # 1440p 时用 50 Mbps，按像素数放大到约 80 Mbps。
            # 串流要求 Mac 到路由器的 Wi-Fi 实际速率明显高于这个值，否则丢帧、延迟高
            bitrate = 80000;
            # 4:2:0 色度抽样让文字边缘发糊、带彩边；4:4:4 需主机编码器支持，不支持时 Moonlight 退回 4:2:0
            yuv444 = true;
            # 「为远程桌面优化鼠标」：发绝对坐标，光标完全跟随 macOS 的触控板曲线；
            # 默认的相对位移会再叠一层 niri 的指针加速，拖动发飘。键名是历史遗留，含义就是绝对鼠标模式
            mouseacceleration = true;
            # 桌面用途不需要防撕裂，VSync 会多出约一帧延迟
            vsync = false;
            # 全屏时把 Cmd 组合键（作为 Super，即 niri 的 Mod）发给主机，而不是被 macOS 截走；
            # 0 关闭 / 1 仅全屏 / 2 总是。Ctrl+Alt+Shift+Z 临时交还键鼠，Ctrl+Alt+Shift+Q 退出串流
            capturesyskeys = 1;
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
