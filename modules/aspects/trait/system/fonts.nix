# 关掉它你会失去：中英文与 Nerd Font 字体包，以及 fontconfig 的抗锯齿 / 子像素渲染设置。
{ lib, ... }:
let
  subpixelOrders = [
    "none"
    "rgb"
    "bgr"
    "vrgb"
    "vbgr"
  ];
in
{
  den.aspects.system.fonts = {

    settings = {
      subpixel = lib.mkOption {
        type = lib.types.enum subpixelOrders;
        default = "none";
        description = ''
          显示器的子像素排列，决定字体用灰度还是次像素抗锯齿。默认 none（灰度）：HiDPI 屏
          上次像素没有收益，OLED 的非标准排列（WRGB / 三角形）开了反而出彩边。只有接普通 LCD
          （IPS / VA 多为 rgb）、像素密度在 ~110 PPI 以下的机器才值得打开。只影响读 fontconfig
          的程序（Qt / Chromium / Electron）和 GTK3；GTK4 程序固定灰度渲染。
        '';
      };
    };

    os =
      { pkgs, ... }:
      {
        fonts.packages = with pkgs; [
          # en & cn
          maple-mono.NF-CN

          nerd-fonts.jetbrains-mono
          sarasa-gothic

          nerd-fonts.comic-shanns-mono
          lxgw-fusionkai

          # others
          nerd-fonts.monaspace
          nerd-fonts.caskaydia-cove
        ];
      };

    nixos =
      { settings, ... }:
      {
        fonts.enableDefaultPackages = lib.mkDefault true;
        fonts.fontconfig = {
          enable = true;
          subpixel.rgba = settings.system.fonts.subpixel;
        };
      };

    # GTK3 在 Wayland 下不读 fontconfig 的 rgba，读的是 gsettings。
    homeManager =
      { settings, ... }:
      let
        order = settings.system.fonts.subpixel;
      in
      lib.mkIf (order != "none") {
        dconf.settings."org/gnome/desktop/interface" = {
          font-antialiasing = "rgba";
          font-rgba-order = order;
        };
      };
  };
}
