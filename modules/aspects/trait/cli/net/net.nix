# 关掉它你会失去：`infra net`——在终端里看 Clash 分流状态、测速、切换节点、给分流线调出口。
# 代理本身不受影响：Clash Verge 与分流配置属于 trait/network/proxy/clash.nix。
#
# 可用条件：本机有 clash 的控制接口（aor.control.clash）。netctl.py 是运行时控制的实现，经 mihomo
# 的外部控制器工作，不在 PATH 上；各动作的细节见它的文件头。`setup` 不在这里实现，转调 clash 的
# 收敛程序——让配置成立是能力自己的事（分界见 ../cli.nix）。
{
  den.aspects.cli.net.homeManager =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      clash = config.aor.control.clash or null;
      netctl =
        pkgs.writers.writePython3Bin "netctl"
          {
            libraries = [ pkgs.python3Packages.pyyaml ];
            makeWrapperArgs = [
              "--prefix"
              "PATH"
              ":"
              (lib.makeBinPath [ pkgs.fzf ])
            ];
            flakeIgnore = [ "E501" ];
          }
          (
            builtins.replaceStrings
              [
                "@controllerConfig@"
                "@converge@"
                "@testUrl@"
                "@aiTestUrl@"
                "@aiTestExpect@"
                "@subscriptionRoute@"
                "@lines@"
              ]
              [
                clash.controllerConfig
                clash.converge
                clash.testUrl
                clash.aiTestUrl
                clash.aiTestExpect
                clash.subscriptionRoute
                (builtins.toJSON clash.lines)
              ]
              (builtins.readFile ./netctl.py)
          );
      control = name: about: {
        inherit name about;
        run = [
          (lib.getExe netctl)
          name
        ];
      };
    in
    {
      aor.cli.domains.net = {
        about = "网络代理：让各类流量走合适的出口，出问题能快速定位和修复";
      }
      // (
        if clash == null then
          { unavailable = "未启用 Clash 代理，目前只在 macOS 上配置"; }
        else
          {
            actions = [
              (control "status" "各分流线的当前出口、订阅状态、连通性；-n 不重新测速")
              (control "fix" "网络不好用时一键修：update，再 tune，最后显示总览")
              (control "pick" "用 fzf 选某个分组的出口")
              (control "tune" "按实测给分流线调出口，不带线名则全部" // { complete = clash.lines; })
              (control "update" "重新拉取所有订阅")
              {
                name = "setup";
                about = "把 Clash Verge 收敛到仓库配置（有差异时会重启 Verge）";
                run = [ clash.converge ];
              }
            ];
          }
      );
    };
}
