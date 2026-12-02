# 关掉它你会失去：Clash Verge 代理客户端，以及按 TurboAI / 国内 / 国外 / AI 分流的配置。
# 在终端里看状态、切节点、调出口是 `infra net`（trait/cli/net），它经这里公开的控制接口工作。
#
# 订阅清单（有哪些订阅、顺序、哪份是汇总订阅）是所有机器共享的事实，放在 sops：
# entity/users/aor/secrets.yaml 的 clash.subscriptions，一个 YAML 列表字符串
#   - name: Forest            # 分组名；provider 名取小写
#     url: https://…          # 订阅链接带 token，所以加密
#   - name: JMS
#     url: https://…
#     summary: true           # 恰好一项：全局脚本只在这份订阅激活时改写
#     ai: true                # 可选：所有节点访问 AI 的出口都实测在支持地区（非 HK/MO/CN/RU），
#                             # 单独成「AI 备用」一档，排在 AI 美国之后；不再参与按节点名猜地区的分档
# 顺序即「自动容灾」的优先级。改订阅只改这里，各机器 switch 后一致。
#
# Clash Verge 一次只激活一份订阅。全局扩展脚本只在汇总订阅激活时启用分流；
# 选其他订阅时保留其原生节点和分组，供现有节点故障时救急。clash-script.js 用
# proxy-providers 同时拉取清单里的所有订阅，再按 TurboAI / 国内 / 国外 / AI 分组。
# 收敛程序 clash-converge（`infra net setup`）把清单套进模板写到 Verge 的 profiles/Script.js；清单里有、Verge 里还没有的
# 订阅经 clash://install-config deep link 交给 Verge 导入（profiles.yaml 归 Verge 写，这里不碰）。
#
# switch 不改动代理：改代理要重启 Verge（断网几秒）、要拉起 GUI，激活环境里也容易失败且没人看。
# activation 只跑 `clash-converge --check` 报告差异；真正应用由你手动 `infra net setup`。
# 新机器第一次 switch 后，打开一次 Clash Verge，再执行一次 `infra net setup`。
#
# Verge 自己的配置（clash-verge.yaml / verge.yaml）只收敛外部控制依赖的几项：开启外部控制器、
# 控制器地址不为空时沿用；追加 Tailscale 系统代理绕过项。控制器 secret 用 Verge 当时的值。
#
# 控制接口 aor.control.clash（术语见 trait/cli/cli.nix）：让配置成立的收敛留在这里，运行时的
# 查看与调优在 trait/cli/net。接口只承诺下面几个字段；模板长什么样、Verge 的文件怎么写不对外。
{
  den.aspects.network.proxy.clash = {
    darwin = {
      homebrew.casks = [ "clash-verge-rev" ];
    };

    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        vergeDir = "${config.home.homeDirectory}/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev";
        subscriptions = config.sops.secrets."clash/subscriptions".path;

        # 分流结构里对外承诺的常量。只在这里定义：构建时填进 clash-script.js，并经控制接口交给
        # trait/cli/net，两边不再各写一份。
        routing = {
          # 通用测速地址
          testUrl = "https://www.gstatic.com/generate_204";
          # AI 线的健康检查：不带 key 访问 Anthropic API，连得上时返回 401
          aiTestUrl = "https://api.anthropic.com/v1/models";
          aiTestExpect = "401";
          # mihomo 拉订阅走的组
          subscriptionRoute = "订阅更新";
          # 分流线，顺序即 infra net 的展示顺序。名字嵌在模板的分组与规则字符串里，没有做成占位符；
          # 下面的 assertion 保证这里列的每一条都是模板里的一个 select 分组。
          lines = [
            "TurboAI"
            "国内"
            "国外"
            "AI"
          ];
        };
        templateSource = builtins.readFile ./clash-script.js;
        template = pkgs.writeText "clash-script.js" (
          builtins.replaceStrings
            [ "__TEST_URL__" "__AI_TEST__" "__AI_EXPECT__" "__ROUTE__" ]
            (map builtins.toJSON [
              routing.testUrl
              routing.aiTestUrl
              routing.aiTestExpect
              routing.subscriptionRoute
            ])
            templateSource
        );
        converge =
          pkgs.writers.writePython3Bin "clash-converge"
            {
              libraries = [ pkgs.python3Packages.pyyaml ];
              flakeIgnore = [ "E501" ];
            }
            (
              builtins.replaceStrings
                [ "@verge@" "@template@" "@subscriptions@" ]
                [ vergeDir "${template}" subscriptions ]
                (builtins.readFile ./clash-converge.py)
            );
      in
      {
        options.aor.control.clash = lib.mkOption {
          default = null;
          description = "clash 的控制接口；null 表示本机没有 Clash Verge（目前只在 macOS 上配置）。";
          type = lib.types.nullOr (
            lib.types.submodule {
              options = {
                converge = lib.mkOption {
                  type = lib.types.str;
                  description = "收敛程序：无参数应用，`--check` 只报告，`--state` 输出 JSON {hint, summary}。";
                };
                controllerConfig = lib.mkOption {
                  type = lib.types.str;
                  description = "mihomo 的配置文件，external-controller 与 secret 从这里读。";
                };
                testUrl = lib.mkOption {
                  type = lib.types.str;
                  description = "各自动组健康检查用的测速地址。";
                };
                aiTestUrl = lib.mkOption {
                  type = lib.types.str;
                  description = "AI 线健康检查的地址。";
                };
                aiTestExpect = lib.mkOption {
                  type = lib.types.str;
                  description = "AI 线健康检查期望的状态码。";
                };
                subscriptionRoute = lib.mkOption {
                  type = lib.types.str;
                  description = "mihomo 拉订阅走的组名。";
                };
                lines = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  description = "分流线的组名，按展示顺序。";
                };
              };
            }
          );
        };

        config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
          aor.control.clash = routing // {
            converge = lib.getExe converge;
            controllerConfig = "${vergeDir}/clash-verge.yaml";
          };

          assertions = map (line: {
            assertion = lib.hasInfix "{ name: ${builtins.toJSON line}, type: \"select\"" templateSource;
            message = "clash.nix 的 routing.lines 里有「${line}」，但 clash-script.js 里没有这个 select 分组。";
          }) routing.lines;

          sops.secrets."clash/subscriptions" = { };

          # 只检查不改动（见文件头）：订阅清单由 sops-nix 解密，darwin 上是异步的 launchd agent，
          # 所以排在 sops-nix 之后，收敛程序再等它最多 15 秒。
          home.activation.clashVerge = lib.hm.dag.entryAfter [ "writeBoundary" "sops-nix" ] ''
            run ${lib.getExe converge} --check || echo "clash-converge --check 失败（不影响本次 switch）" >&2
          '';
        };
      };
  };
}
