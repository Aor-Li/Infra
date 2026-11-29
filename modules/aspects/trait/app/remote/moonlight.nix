# 关掉它你会失去：Moonlight 客户端，无法连 Sunshine 主机（service/remote/sunshine）的远程桌面。
{
  den.aspects.app.remote.moonlight = {
    darwin = {
      homebrew.casks = [ "moonlight" ];
    };

    homeManager =
      { lib, pkgs, ... }:
      lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        home.packages = [ pkgs.moonlight-qt ];
      };
  };
}
