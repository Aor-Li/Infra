# 提供：受管 Run 可以点名使用的容器账号 cc-claude——在专线容器里运行的 Claude。
#
# 「启动器」形态（见 ./account.nix）。容器是仓外的部署（/nfs/aor/container/claude，说明在它的 docs/README.md）：
# 独立的 HOME 和登录，流量走专线，入口是它的 container.sh，日常用法是别名 cc-claude。这里只负责把受管 Run
# 送进去，不管理容器本身；部署目录不在的机器上这个账号显示为不可用。
#
# 启动器没有直接调用 container.sh claude：`docker compose exec` 不继承宿主机的环境，而 container.sh 只透传
# 固定的几个 Rex 变量，Run 的身份（INFRA_AGENT_*）带不进去。所以这里照它的 cmd_claude 重写了同一条命令，
# 多透传这三个变量；container.sh 那一段改动时这里要跟着改。
#
# 容器带来的限制：
#   - 只能用于 Delegated Run。Main Run 要对账各 Run 的进程，容器里看不到宿主机的进程编号。
#   - 只能跑写权限的 Role。只读靠 harness 的沙箱，镜像里没有 bubblewrap 和 socat。
#   - 不激活开发环境：容器里没有 nix daemon。
#   - `infra` 不在容器的 PATH 上，回报时用宿主机 profile 里的绝对路径（/home 和 /nix 都挂进了容器）。
#   - Root 必须在容器看得见的路径下（/nfs、/home、/data），/tmp 下的不行。
#   - 目录信任和登录是容器里那份 Claude 自己的，第一次要由用户在容器里完成。
{
  den.aspects.ai.account.cc-claude.homeManager =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      deployment = "/nfs/aor/container/claude";
      launcher = pkgs.writeShellApplication {
        name = "cc-claude-run";
        text = ''
          workdir=$1
          shift
          prefix=()
          while [[ "$1" != -- ]]; do
            prefix+=("$1")
            shift
          done
          shift
          cd ${deployment}
          home=$(sed -n 's/^CC_HOME=//p' .env | tail -1)
          if [ -z "''${CC_HOSTNAME:-}" ]; then
            CC_HOSTNAME=$(sed -n 's/^CC_HOSTNAME=//p' .env | tail -1)
            [ -n "$CC_HOSTNAME" ] || CC_HOSTNAME="$(hostname -s)-cc"
          fi
          export CC_HOSTNAME
          # show 不能拿容器里的 PID 和宿主机的进程登记对照。
          pass=(-e INFRA_AGENT_ELSEWHERE=1)
          for v in INFRA_AGENT_GENERATION INFRA_AGENT_JOB INFRA_AGENT_RUN INFRA_AGENT_ROOT \
            REX_SESSION REX_BLOCK REX_BIN_DIR TERM_PROGRAM TERM_PROGRAM_VERSION COLORTERM; do
            [ -n "''${!v:-}" ] && pass+=(-e "$v=''${!v}")
          done
          # 不 exec：pane 被关掉时宿主机这边的 docker 客户端会退出，但容器里的进程不会跟着结束
          # （实测 2026-12-11：close 之后容器里的 claude 还活着）。所以留一层 shell，退出时把容器里
          # 带着这个 Run 身份的进程清掉。Rex 关 pane 发的是 HUP；被 KILL 时这一步跑不到。
          cleanup() {
            trap - EXIT HUP TERM INT
            [ -n "''${INFRA_AGENT_RUN:-}" ] || return 0
            # shellcheck disable=SC2016
            docker compose exec -T -e "K_JOB=''${INFRA_AGENT_JOB:-}" -e "K_RUN=$INFRA_AGENT_RUN" \
              -e "K_ROOT=''${INFRA_AGENT_ROOT:-}" claude sh -c '
                for p in /proc/[0-9]*; do
                  e=$p/environ
                  grep -qzx "INFRA_AGENT_RUN=$K_RUN" "$e" 2>/dev/null \
                    && grep -qzx "INFRA_AGENT_JOB=$K_JOB" "$e" 2>/dev/null \
                    && grep -qzx "INFRA_AGENT_ROOT=$K_ROOT" "$e" 2>/dev/null \
                    && kill "''${p#/proc/}" 2>/dev/null
                done
                true' >/dev/null 2>&1 || true
          }
          trap cleanup EXIT
          trap 'exit 129' HUP
          trap 'exit 143' TERM
          docker compose exec "''${pass[@]}" --workdir "$workdir" \
            claude "''${prefix[@]}" bash -l "$home/cc专线/启动Claude.sh" "$@"
        '';
      };
    in
    {
      aor.agent.accounts.cc-claude = {
        harness = "claude";
        about = "专线容器里的 Claude 账号；只能用于写权限的 Delegated Run";
        launcher = [
          (lib.getExe launcher)
          "{cwd}"
          "{commandPrefix}"
          "--"
        ];
        requires = [ "${deployment}/compose.yaml" ];
        main = false;
        nestedDelegation = false;
        access = [ "write" ];
        note = "你在容器里运行：`infra` 不在 PATH 上，回报时把 `infra` 写成 ${config.home.profileDirectory}/bin/infra。";
      };
    };
}
