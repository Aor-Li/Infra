# 关掉它你会失去：开机后的图形登录界面（greetd + DMS greeter），只能在 tty 登录后手动执行 `niri-session`。
{ lib, ... }:
{
  den.aspects.desktop.session.display-manager = {

    settings = {
      autoLogin = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          开机后跳过 greeter，直接以主用户进入图形会话。给无人值守、需要远程桌面（Sunshine 等
          依赖已登录会话的服务）的机器用。代价：碰得到机器的人直接进桌面；且没有输入密码，
          gnome-keyring 不会随登录解锁，第一次用到密钥环时会弹窗。
        '';
      };
    };

    # 静态 attrset，host 在 class 层要（见 system/platform/mac.nix 的说明）。
    nixos =
      {
        config,
        host,
        settings,
        ...
      }:
      let
        primaryUser = lib.head (lib.attrNames host.users);
      in
      {
        # nixpkgs 自带的 DMS greeter：跑在 niri 里的 quickshell 登录界面，经 greetd 拉起会话。
        services.displayManager.dux-greeter = {
          enable = true;
          compositor.name = "niri";
          # 每次启动 greetd 前从主用户目录复制 DMS 的设置 / 壁纸 / 配色，登录界面与桌面同一套外观
          configHome = config.users.users.${primaryUser}.home;
        };

        # dux-greeter 读这个选项生成 greetd 的 initial_session：只在 greetd 首次启动时自动登录，
        # 注销后回到 greeter
        services.displayManager.autoLogin = lib.mkIf settings.desktop.session.display-manager.autoLogin {
          enable = true;
          user = primaryUser;
        };

        # 登录时用同一个密码解锁 gnome-keyring（niri 会话的 Secret portal），
        # 浏览器等程序不会再单独弹出解锁密钥环的窗口
        security.pam.services.greetd.enableGnomeKeyring = true;
      };
  };
}
