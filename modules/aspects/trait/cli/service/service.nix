# 提供：`infra service`——查看本仓实现的常驻服务的状态，暂停、恢复、在前台试跑一轮、看日志、放行。
# 服务本身（单元、程序与规则）属于各服务自己的 trait（如 trait/service/sync/todoist.nix）。
#
#   infra service status [名字]         是否暂停、是否在运行、最近一轮的结果和输出；不带名字则全部
#   infra service start <名字>          删掉暂停标记并启动
#   infra service stop <名字>           写暂停标记并停掉它的单元；重启与 switch 之后仍然停着
#   infra service run <名字> [参数…]    在前台跑一轮，参数交给服务程序（如 --dry-run）；暂停时也能跑
#   infra service log <名字> [参数…]    journalctl，默认最近 50 行；参数交给 journalctl（如 -f）
#   infra service confirm <名字>        服务自己停下来等人确认时放行（如 todoist 的防误删闸）
#
# 只作用于本机，没有跨机器转发：从别的机器用 ssh 调用。
#
# 可用条件：本机有登记的服务（aor.control.service 非空；接口与暂停机制见 trait/service/sync/sync.nix）。
# servicectl.py 是实现，不在 PATH 上。
{
  den.aspects.cli.service.homeManager =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      services = config.aor.control.service or { };
      servicectl = pkgs.writers.writePython3Bin "servicectl" { flakeIgnore = [ "E501" ]; } (
        builtins.replaceStrings [ "@services@" ] [ (builtins.toJSON services) ] (
          builtins.readFile ./servicectl.py
        )
      );
      control = name: about: {
        inherit name about;
        run = [
          (lib.getExe servicectl)
          name
        ];
        complete = lib.attrNames services;
      };
    in
    {
      aor.cli.domains.service = {
        about = "常驻服务：查看状态、暂停与恢复、前台试跑";
      }
      // (
        if services == { } then
          { unavailable = "本机没有启用本仓实现的常驻服务"; }
        else
          {
            actions = [
              (control "status" "是否暂停、是否在运行、最近的结果；不带名字则全部")
              (control "start" "恢复运行：删掉暂停标记并启动")
              (control "stop" "持久暂停：重启与 switch 之后仍然停着，直到 start")
              (control "run" "在前台跑一轮，参数交给服务程序（如 --dry-run）")
              (control "log" "看日志，参数交给 journalctl（如 -f）")
              (control "confirm" "服务停下来等人确认时放行（如防误删的闸）")
            ];
          }
      );
    };
}
