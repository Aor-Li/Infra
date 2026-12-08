{
  # 静态 attrset，host 在 class 层要：写成 `{ host, ... }:` 的参数化 aspect 会在 host 与
  # host+user 两个上下文各展开一次，下面的 systemPath 这类 list 会被合并两遍。
  den.aspects.system.platform.mac.darwin =
    {
      config,
      host,
      lib,
      pkgs,
      ...
    }:
    let
      user = config.system.primaryUser;
      home = config.users.users.${user}.home;

      # 安装来源冲突检查：nix 之外还有 App Store、手动拖入、程序自注册 CLI 等安装途径，
      # 同一软件会悄悄并存两份（旧版被 Spotlight / URL scheme 打开，或旧 CLI 链接悬空）。
      # 每次 switch 末尾只报告，不删除、不让激活失败；处理方式由人决定。
      #   - 同一 bundle ID 出现在多个 .app 位置
      #   - /usr/local/bin、brew bin 下的悬空链接，以及被 nix 同名程序遮蔽的条目
      audit = pkgs.writeShellApplication {
        name = "darwin-install-audit";
        text = ''
          found=0
          warn() { found=1; echo "warning: $*"; }

          declare -A apps
          for d in /Applications "/Applications/Nix Apps" "${home}/Applications" "${home}/Applications/Home Manager Apps"; do
            for app in "$d"/*.app; do
              [[ -e $app ]] || continue
              id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null) || continue
              apps[$id]+="''${apps[$id]:+$'\n'}    $app"
            done
          done
          for id in "''${!apps[@]}"; do
            [[ ''${apps[$id]} == *$'\n'* ]] && warn "同一应用装了多份（$id）："$'\n'"''${apps[$id]}"
          done

          nixbins=(/run/current-system/sw/bin "/etc/profiles/per-user/${user}/bin" "${home}/.nix-profile/bin")
          for d in /usr/local/bin "${config.homebrew.prefix}/bin"; do
            for f in "$d"/*; do
              [[ -L $f || -e $f ]] || continue
              if [[ ! -e $f ]]; then
                warn "悬空链接：$f -> $(readlink "$f")"
                continue
              fi
              for nd in "''${nixbins[@]}"; do
                if [[ -e $nd/''${f##*/} ]]; then
                  warn "被 nix 遮蔽，不会被调用：$f（生效的是 $nd/''${f##*/}）"
                  break
                fi
              done
            done
          done

          if ((found)); then
            echo "以上为安装来源冲突检查的提示（system/platform/mac.nix），不影响本次激活。"
          fi
        '';
      };
    in
    {
      # 排在 postActivation 末尾，home-manager 的应用目录此时已更新。
      system.activationScripts.postActivation.text = lib.mkAfter ''
        echo "checking for duplicate installs..." >&2
        ${lib.getExe audit} || true
      '';

      # brew 追加在 PATH 末尾，nix 提供的同名程序优先。不用 homebrew.enable*Integration：
      # 它走 `brew shellenv`，会把 /opt/homebrew/bin 插到 PATH 最前面。
      environment.systemPath = lib.mkAfter [
        "${config.homebrew.prefix}/bin"
        "${config.homebrew.prefix}/sbin"
      ];

      homebrew = {
        enable = true;
        onActivation = {
          autoUpdate = true;
          upgrade = true;
          cleanup = "zap";
          # brew bundle 默认只在每个 cask 完成后打一行，下载/升级期间整段静默，
          # 看起来像激活卡死；--verbose 让下载进度和每个子命令实时输出。
          extraFlags = [ "--verbose" ];
        };
      };

      networking = {
        computerName = host.hostName;
        localHostName = host.hostName;
      };
    };
}
