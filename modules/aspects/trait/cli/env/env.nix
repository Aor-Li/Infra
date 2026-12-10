# 关掉它你会失去：`infra env`——把代码仓绑定到 Project 的命令行入口。
# 进入 Env 的能力本身不受影响：devenv、目录 hook 与绑定程序属于 trait/env。
#
# 领域叫 env 而不是 devenv：跟随仓库的术语（Env / Project / 绑定，见 trait/env/env.nix），
# 不绑定在实现它的工具上。
#
# 可用条件：本机有 Env 的控制接口（aor.control.env）。这里只有转调，没有自己的程序——绑定是让 Env
# 成立的动作，实现留在 trait/env/runtime/devenv.nix（分界见 ../cli.nix）。在 Env 之上查看、
# 管理绑定的动作以后加在这里。
{
  den.aspects.cli.env.homeManager =
    { config, ... }:
    let
      env = config.aor.control.env or null;
    in
    {
      aor.cli.domains.env = {
        about = "开发环境：每个代码仓一套，进入目录时生效、离开即失效";
      }
      // (
        if env == null then
          { unavailable = "未启用 env.runtime"; }
        else
          {
            actions = [
              {
                name = "bind";
                about = "把当前代码仓绑定到 Project；--live 绑到 Infra 工作区（调试 Env 用）";
                run = [ env.bind ];
                complete = [ "--live" ] ++ env.projects;
              }
            ];
          }
      );
    };
}
