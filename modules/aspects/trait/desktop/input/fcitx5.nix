# 关掉它你会失去：Linux 图形会话里的中文输入（fcitx5 + 拼音 / Rime）。
{
  den.aspects.desktop.input.fcitx5.nixos =
    { pkgs, ... }:
    {
      i18n.inputMethod = {
        enable = true;
        type = "fcitx5";
        fcitx5 = {
          waylandFrontend = true;
          addons = with pkgs; [
            # GTK/Qt 应用输入支持
            fcitx5-gtk
            kdePackages.fcitx5-qt

            # "开箱即用"的中文拼音/双拼/码表等（更像你想要的"基础中英文能力"）
            qt6Packages.fcitx5-chinese-addons

            # 如果你偏好 Rime（可选，但很多人会用）
            fcitx5-rime
            rime-data

            # GUI 配置工具（可选）
            kdePackages.fcitx5-configtool
          ];

          # 默认输入法组：英文键盘 + 拼音（Ctrl+Space 切换）。写进 /etc/xdg/fcitx5/profile，
          # 只在用户还没有 ~/.config/fcitx5/profile 时生效：系统 locale 是 en_US，不声明的话
          # fcitx5 首次启动只会生成一个只有 keyboard-us 的 profile。之后在 GUI 里调整的结果
          # 保存在用户 profile 里，以用户的为准。
          settings.inputMethod = {
            GroupOrder."0" = "Default";
            "Groups/0" = {
              Name = "Default";
              "Default Layout" = "us";
              DefaultIM = "pinyin";
            };
            "Groups/0/Items/0".Name = "keyboard-us";
            "Groups/0/Items/1".Name = "pinyin";
          };
        };
      };
    };
}
