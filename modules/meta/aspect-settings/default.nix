# aspect 自带的类型化配置项（aspect-settings）。
#
# 只有单个 aspect 关心的开关不该往 host schema 上堆——它属于那个 aspect 自己。
# 这个特性让 aspect 声明自己的选项、实体填值、aspect 再读回来：
#
#   ① aspect 声明   den.aspects.system.power.sleep.settings.neverSleep = mkOption {...}
#   ② 实体填值      den.hosts.x86_64-linux.Tobimune.settings.system.power.sleep.neverSleep = true
#   ③ aspect 消费   nixos = { settings, ... }: ... settings.system.power.sleep.neverSleep
#
# ② 的路径与 ① 逐段一致，因为 _lib/tree.nix 把整棵 aspect 树按同样的路径镜像成了
# 选项树。加一个 setting 只需要改 aspect 自己，永远不用回到这个目录。
#
# 适用范围：只有单个 aspect 关心的开关。真正跨 trait 的笼统属性（role / distro / virt）留在 host schema。
#
# 规则：
#   - aspect 上的 `settings` 只是声明槽，填值一律走实体路径；写反了由 _lib/lint.nix 在求值期报错。
#   - 不给 `default` 即必填：include 了这个 aspect 却没给值，求值失败。必须由机器告知的事实
#     （磁盘 ID、AS 号）这样声明；有合理全局值的一律给 `default`。
#   - 只声明在静态 attrset 形态的 aspect 上。`den.aspects.x = { host, ... }: { … }` 的函数体生成器
#     看不进去；需要 `host` 时在 class 那一层要：`nixos = { host, settings, ... }: …`。
#   - host 上的值同时作用于系统层和该 host 的 home-manager 用户；standalone home 在 `den.homes` 上
#     单独写，不做 host → home 的级联（见下面 policy 的注释）。
#
# 下面是这个特性的全部三个挂载点：保留字、声明侧（schema）、消费侧（policy）。
# 特性根目录参与 import-tree 自动导入；只有 `_lib/` 中的实现细节不参与。
{ den, lib, ... }:
let
  tree = import ./_lib/tree.nix { inherit den lib; };
  lint = import ./_lib/lint.nix { inherit den lib tree; };
in
{
  den = {
    # 必须先保留：否则 tree.nix 的遍历会把 `settings` 当成子 aspect 走进去，一路
    # 钻进 mkOption 的 `type`（lib.types.* 的 functor.type 是自引用的）后栈溢出。
    # 症状是 `error: stack overflow; max-call-depth exceeded`。
    #
    # 副作用：`settings` 成了保留字，不能再有 aspect 叫这个名字（`nix.settings`
    # 因此改名成 `nix.conf`）。
    reservedKeys = [ "settings" ];

    # 声明侧。挂在 den.schema.conf 而不是 den.schema.host，因为 den 会把 conf 同时
    # import 进 host / user / home 三种实体——standalone home（den.homes）也就跟着有了
    # 同一棵 settings 树。
    schema.conf.options.settings = lib.mkOption {
      type = lib.types.submodule [
        tree.settingsModule
        lint
      ];
      default = { };
      description = "各 aspect 自带的类型化配置项，按 aspect 路径寻址。";
    };

    # 消费侧。把实体上的 settings 注入成 aspect 的上下文参数，aspect 写
    # `{ settings, ... }:` 就行，不用关心这次求值在 host 还是 home 的 pipeline 里，
    # 也不用写 `host.settings.<很长的路径>`。
    #
    # 取值来源：
    #
    #   nixosConfigurations / darwinConfigurations —— ctx 里只有 host → host.settings
    #     （host 内嵌的 home-manager 用户同样在这条 pipeline 里，也读 host.settings）
    #   homeConfigurations（standalone）           —— ctx 里有 home  → home.settings
    #
    # 即「谁产出这份配置就读谁的 settings」，刻意不做级联。`aor@turbo-ai` 这种没有对应
    # host 的 standalone home，den 只合成 `{ name = ...; }` 当 host 上下文，它没有
    # settings，正好落到 home。
    policies.settings-injection =
      {
        host ? null,
        home ? null,
        ...
      }:
      [
        (den.lib.policy.resolve {
          # 两个 `or` 依次兜底；throw 是惰性的，真正有 aspect 去读 settings 时才会炸。
          settings =
            home.settings or host.settings
              or (throw "den: settings-injection 在既无 host 也无 home 的 scope 上被读取，无法解析 settings。");
        })
      ];
  };
}
