# 关掉它你会失去：进入带 .envrc 的目录时自动加载环境（nix-direnv 缓存 flake / shell.nix 的求值）。
#
# Project 的绑定不走它：代码仓里没有 .envrc，激活靠 devenv 自己的 hook。
{
  den.aspects.env.runtime.direnv.homeManager = {
    programs.direnv = {
      enable = true;
      nix-direnv.enable = true;
    };
  };
}
