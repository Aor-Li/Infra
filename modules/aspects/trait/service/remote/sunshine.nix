# 关掉它你会失去：Sunshine 串流主机（配合 Moonlight 远程游戏 / 桌面）。
{
  den.aspects.service.remote.sunshine.nixos =
    { config, ... }:
    let
      # 与 nixpkgs sunshine 模块的 openFirewall 相同的端口偏移（基准端口默认 47989）：
      # TCP 47984 HTTPS / 47989 HTTP / 47990 Web UI / 48010 RTSP，UDP 47998–48000 / 48002 / 48010 音视频与控制流
      port = config.services.sunshine.settings.port;
      offsets = map (offset: port + offset);
    in
    {
      services.sunshine = {
        enable = true;
        # KMS 直接抓屏需要 CAP_SYS_ADMIN；不依赖 compositor 是否实现 portal / screencopy，niri 下最稳
        capSysAdmin = true;
        # 钉死 KMS，不让 Sunshine 自动探测。niri 没有 portal 的 RemoteDesktop 接口，探测会退到
        # portal ScreenCast，在屏幕上弹「Share Screen」对话框等人点——无人值守时 Sunshine 卡在启动阶段、
        # 不监听任何端口。副作用：settings 非空时模块改用 store 里的只读配置文件，Web UI 里改的设置不会保存
        # （配对状态与登录凭据仍在 ~/.config/sunshine，不受影响）。
        settings.capture = "kms";
        # Web UI（设管理员密码、输配对 PIN）的 CSRF 校验只认 localhost 系的 origin，经 Tailscale IP 直接打开会被拦。
        # 不往这里加 csrf_allowed_origins（得写死每台机器的 tailnet 地址），而是走 SSH 隧道：
        #   ssh -N -L 47990:localhost:47990 <host>，再打开 https://localhost:47990
      };

      # 不用 openFirewall（会对所有接口放行）：只对 Tailscale 私网开放，局域网与公网都连不进来
      networking.firewall.interfaces.tailscale0 = {
        allowedTCPPorts = offsets [
          (-5)
          0
          1
          21
        ];
        allowedUDPPorts = offsets [
          9
          10
          11
          13
          21
        ];
      };
    };
}
