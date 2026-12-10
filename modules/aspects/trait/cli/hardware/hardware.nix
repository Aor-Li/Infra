# 关掉它你会失去：`infra hardware`——并发 ssh 到一组主机，表格展示 CPU / 内存 / GPU 使用情况与占用用户。
#
#   infra hardware status   总览。每张卡一行，按主机排列；`-f` 只看空闲卡，`-v` 附带 CPU 用户，
#                           `-w 5` 每 5 秒原地刷新
#   infra hardware tasks    逐个列出自己的 GPU 任务：完整命令 / 工作目录 / arena 登记
#   infra hardware wait     `infra hardware wait dgx0019:0-7` 阻塞到这些卡空闲（无进程、显存低、arena
#                           无未过期登记），等待期间用 OSC 7501 把所在终端标成 blocked，Rex 里一眼能看出
#                           哪个 agent 卡在等 GPU
#
# 三个动作背后是同一个程序 hwstat.py（按标志切换模式），它不在 PATH 上。
# 远端只需要 bash / top / ps（以及可选的 nvidia-smi），不需要装任何东西；连不上的主机单独报告。
#
# 查询范围只有一个来源：settings.hosts，由实体逐台写明。命令行不能增减主机，wait 的卡也必须
# 落在范围内。没填的机器上没有东西可查，领域标为不可用。
#
# 同时给 Claude Code / Codex 各装一个 gpu-wait skill，让 agent 等卡时用它而不是自己写轮询。
# skill 里写的是 gpu-wait（= hwstat --wait）的 store 绝对路径：容器里的 Claude 没有 ~/.nix-profile，
# 但挂了 /nix。
{ lib, ... }:
{
  den.aspects.cli.hardware = {
    settings.hosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "`infra hardware` 的查询范围：逐台写明的 ssh 目标（可用 ~/.ssh/config 里的别名），按此顺序展示。只写当前能 ssh 上的机器，不用区间推导。";
    };

    settings.retiring = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "集群机器迁移中会被移除的主机；`infra hardware status` 在主机名下标「将移除」，方便判断服务往哪部署。迁移结束后清空。";
    };

    settings.arenaRegistry = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "arena registry 目录；设置后 `infra hardware tasks` 会把自己的任务与 arena 登记对上。";
    };

    homeManager =
      {
        lib,
        pkgs,
        settings,
        ...
      }:
      let
        cfg = settings.cli.hardware;
        hwstat = pkgs.writers.writePython3Bin "hwstat" {
            # 长行是表格格式化与远端探测脚本
            flakeIgnore = [ "E501" ];
          } (
            builtins.replaceStrings
              [
                "@HOSTS@"
                "@ARENA@"
                "@RETIRING@"
              ]
              [
                (builtins.toJSON cfg.hosts)
                (builtins.toJSON cfg.arenaRegistry)
                (builtins.toJSON cfg.retiring)
              ] (
              builtins.readFile ./hwstat.py
            )
          );

        gpuWait = pkgs.writeShellScriptBin "gpu-wait" ''
          exec ${lib.getExe hwstat} --wait "$@"
        '';

        skill = builtins.replaceStrings [ "@GPU_WAIT@" ] [ (lib.getExe gpuWait) ] (
          builtins.readFile ./gpu-wait/SKILL.md
        );
      in
      {
        aor.cli.domains.hardware = {
          about = "计算资源：掌握集群的占用情况，找到并等到可用的 GPU";
          unavailable = if cfg.hosts == [ ] then "未配置查询范围，见 settings.cli.hardware.hosts" else null;
          actions = [
            {
              name = "status";
              about = "各主机的 GPU / CPU / 内存占用";
              run = [ (lib.getExe hwstat) ];
            }
            {
              name = "tasks";
              about = "逐个列出自己的 GPU 任务";
              run = [
                (lib.getExe hwstat)
                "--tasks"
              ];
            }
            {
              name = "wait";
              about = "阻塞到指定的卡空闲";
              run = [
                (lib.getExe hwstat)
                "--wait"
              ];
            }
          ];
        };

        programs.claude-code.skills.gpu-wait = skill;
        programs.codex.skills.gpu-wait = skill;
      };
  };
}
