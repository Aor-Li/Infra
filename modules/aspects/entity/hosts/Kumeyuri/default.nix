# macbook air（公司机）
# include 同时作用于系统侧与 home 侧，见 Enten/default.nix。
{ den, ... }:
{
  den.hosts.aarch64-darwin.Kumeyuri = {
    virt = "none";
    distro = "darwin";
    role = "laptop";
    users.aor = {
      fullname = "aor";
      email = "liyifeng@philoai.com";
    };

    # Notes：有 Obsidian 并登录了 Sync，可写（判据见 trait/repo/notes.nix）
    settings.repo.notes.access = "rw";

    # 本机的 Rex server 经 tailnet 节点 rex-kumeyuri 供其他机器连入（见 multiplexer/rex.nix），
    # 所以不能睡。常接电源和外接显示器，合盖也不会睡。
    settings.system.power.sleep.neverSleep = true;

    # Rex：经 SSH 隧道连远端的个人 server（见 multiplexer/rex.nix），Rex.app 里 Add Remote Host 填
    # http://127.0.0.1:<localPort>。隧道走 ~/.ssh/config 里与条目同名的别名（对应 entity 的 provides.ssh），
    # 需能免交互登录（BatchMode）。remoteSocket 里的数字是 aor 在那台机器上的 uid（`id -u`）。
    settings.dev.shell.multiplexer.rex.tunnels = {
      # TurboAI 集群 dgx0020 上的 aor@turbo-ai
      TurboAI = {
        localPort = 17297;
        remoteSocket = "/run/user/9461/rex/server.sock";
      };
    };
  };

  den.aspects.Kumeyuri.includes = [
    den.aspects.repo.notes
    den.aspects.network.vpn.tailscale
    den.aspects.desktop.session.compositor.defi
    den.aspects.app
    den.aspects.app.media.netnewswire
    den.aspects.desktop.input.karabiner
    den.aspects.desktop.input.mos
    den.aspects.desktop.shell.notchnook
    den.aspects.dev.editor.vscode
    den.aspects.dev.editor.cursor
    den.aspects.service.remote.rustdesk
    den.aspects.app.remote.moonlight
    den.aspects."aor@turbo-ai".provides.ssh
    den.aspects.Tobimune.provides.ssh
    den.aspects.dev.shell.multiplexer.rex
    den.aspects.ai.mcp.todoist
  ];
}
