# 关掉它你会失去：niri 上的顶栏 / 通知 / launcher（DankMaterialShell）以及它托管的 niri 配置片段。
{ inputs, ... }:
{
  flake-file.inputs = {
    dms.url = "github:AvengeMedia/DankMaterialShell";
    dms.inputs.nixpkgs.follows = "nixpkgs";
  };

  # DMS 本体由下面的 home 侧安装；系统侧只开它的控件依赖的系统服务
  # （与上游 nixosModules.dank-material-shell 的默认一致，但不重复安装 dms 包）。
  den.aspects.desktop.shell.quickshell.dank.nixos =
    { lib, ... }:
    {
      services.power-profiles-daemon.enable = lib.mkDefault true; # 电源模式切换
      services.accounts-daemon.enable = lib.mkDefault true; # 用户头像 / 显示名
      services.geoclue2.enable = lib.mkDefault true; # 夜间模式按位置定日落
      services.upower.enable = lib.mkDefault true; # 电池 / 外设电量
      security.polkit.enable = lib.mkDefault true; # DMS 自带 polkit 认证弹窗
    };

  den.aspects.desktop.shell.quickshell.dank.homeManager =
    { config, lib, ... }:
    {
      imports = [
        inputs.dms.homeModules.dank-material-shell
        inputs.dms.homeModules.niri
      ];

      programs.dank-material-shell = {
        enable = true;

        managePluginSettings = true;
        systemd.enable = false;
        niri.enableSpawn = true; # Auto-start DMS with niri, if enabled

        niri.includes = {
          enable = true;
          override = true;

          filesToInclude = [
            "alttab"
            "binds"
            "colors"
            "cursor"
            "layout"
            "outputs"
            "windowrules"
          ];
        };
      };

      # 把 dms/ 挂到 ~/.config/niri/dms，供上面的 includes 引用；链回仓库工作区，改 kdl 即刻生效
      xdg.configFile."niri/dms".source = config.lib.repo.link ./dms;

      # 本机专有的 niri 片段（如某个输出的自定义模式）：entity 写 xdg.configFile."niri/host.kdl"。
      # niri-flake 的类型化 settings 表达不了 `mode custom=true`，dms/ 又是各主机共用的，所以单开一个入口。
      # 放在最后 include，覆盖前面同名 output 的设置；文件不存在时 optional 跳过。
      # niri-config-dms 是上面 dms 模块生成 config.kdl 的条目，text 是 lines 类型，这里追加一行。
      xdg.configFile.niri-config-dms.text = lib.mkAfter ''include optional=true "host.kdl"'';
    };
}
