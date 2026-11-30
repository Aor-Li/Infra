# 关掉它你会失去：通过 Tailscale 私有网络访问其他设备的能力。
#
# 由需要它的 host 显式 include，不进基线；standalone home 不安装。
#
# 首次登录在实机上手动完成，nix 管不到，之后设备身份留在本机，switch 不需要重新登录：
#   NixOS   sudo tailscale up，打开输出的链接授权
#   macOS   open /Applications/Tailscale.app，完成 VPN / 网络扩展授权后在客户端里登录
# 所有设备登录同一个 tailnet。不要把 auth key 写进仓库。
#
# 入网只提供可达性：SMB、网页、SSH 等服务仍要各自监听并在防火墙放行。
# 与 Clash 共存所需的直连规则、MagicDNS 策略和系统代理绕过项归 network/proxy，见那里的注释。
# 不要在 shell 里显式指定代理去访问 Tailscale 地址，那会绕过系统的 bypass 判断。
{
  den.aspects.network.vpn.tailscale = {
    # 系统级隧道需要在没有用户会话时仍然工作。
    # 只开放 Tailscale 的 UDP 监听端口以帮助直连，没有整体信任 tailscale0。
    nixos.services.tailscale = {
      enable = true;
      openFirewall = true;
    };

    # 使用官方 Standalone GUI，与 macOS 的 VPN / 网络扩展集成。
    # 不同时启动 nix-darwin 的 tailscaled，避免两个客户端争用网络。
    # CLI 在 app 内：/Applications/Tailscale.app/Contents/MacOS/Tailscale
    #
    # 首次安装若在 sudo 密码提示处中断，Caskroom 会留下记录但没有 app，之后的 switch 会跳过安装。
    # 表现为 brew info --cask tailscale-app 显示已装而 /Applications/Tailscale.app 不存在；
    # 在本机执行一次 brew reinstall --cask tailscale-app 即可，不需要反复 switch。
    darwin.homebrew.casks = [ "tailscale-app" ];
  };
}
