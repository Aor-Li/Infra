# 配置结构与归属原则

这是 Claude Code、Codex、Cursor 与 OpenCode 共用的项目规则和上下文正本。
规则只在本文件维护；各工具的兼容入口只负责加载它，不复制正文。

本仓库 `modules/` 下的组织方式，以及"新增一个东西该放哪"的判定规则。
新增、移动任何配置前先读本文；与本文冲突的改动要么改代码，要么先改本文。

## 0. 分层

```
modules/
├── flakes/        flake 自身：外部 input 与顶层 flakeModule
├── meta/          框架层：den 自己的形状
│   ├── schema/        实体的选项定义（conf 全局 / host / user / home）
│   └── aspect-settings/   aspect 本地类型化选项，见 6.1
└── aspects/
    ├── default/   基线：所有实体都吃到的 den.default
    ├── entity/    谁：hosts/、users/、homes/（standalone）与 devices/，只声明身份 + include 哪些 trait
    └── trait/     配什么：唯一定义能力的地方
```

**仓库根目录只放**：flake 入口（`flake.nix`、`flake.lock`）、`modules/`、`README.md`、`AGENTS.md`、
`scripts/`（仅限 nix 可用之前要运行的引导脚本：只做 nix 能用之前必须做的检查与设置注入，然后转调
flake 应用，流程本身在 `trait/cli/entity/`）、`docs/adr/`。其余一律进 `modules/` 并找到 owner。
说明性文字以注释形式写在最深的相关 `.nix` 文件里，不新建 README，局部术语也定义在那里，不建全局术语表；
需要独立版本的依赖声明为额外的 flake input，不构成放在 `modules/` 之外的理由。

`entity/devices/` 放不受 nix 管理的外部设备（如 NAS）：不声明 `den.hosts` / `den.homes`，不生成任何配置，
只记录身份与让它入网所需的载荷；需要连接它时，在该目录提供连接 aspect，做法与 `homes/` 相同。

每个 host / standalone home 的实体声明（`den.hosts.<system>.<Name>` / `den.homes.<system>."<user>@<name>"`：
`virt` / `distro` / `role` / `users` / `settings`）写在它自己目录的 `default.nix` 最前面，后面接
`den.aspects.<Name>` 的 includes 与 class 配置——一台机器一个目录，没有集中的清单文件。
横向总览只有 `README.md` 的设备表，增删机器或改身份属性时同步改它。

`entity` / `trait` 这一层**不参与属性路径**——`trait/dev/dev.nix` 声明的是
`den.aspects.dev`，`entity/hosts/Enten.nix` 声明的是 `den.aspects.Enten`。
它是给人看的分类标签，改名是零成本的纯 rename。

**没有 preset 层。** 组合决策只有两个来源：

- 全体适用 → `aspects/default/default.nix` 的 `den.default.includes`
- 个体差异 → `entity/hosts/<Host>/default.nix` 里显式 include

nixos / darwin 主机上的 home-manager 作为系统模块运行（随系统 switch 一起生效）。用户
`aor` include 了 den 的 `host-aspects` battery，所以 host 上 include 的 trait 会同时把
`nixos`/`darwin` class 落到系统、把 `homeManager` class 落到 `home-manager.users.aor`——
entity 里写一行就够：

```nix
den.aspects.Enten.includes = [ den.aspects.desktop ];  # 系统侧 + home 侧
```

本仓在各机器上的位置是 `<home>/repos/Infra`，与其他托管仓放在一起（见 `trait/repo/repo.nix`）；
home 目录不合平台约定的机器在实体声明里写 `homeDirectory`，托管仓根目录或本仓位置要改时写
`reposRoot` / `repoRoot`（都在 `meta/schema/identity.nix`）。

SSH 连接身份跟随所属 entity：系统主机放 `entity/hosts/<Name>/ssh.nix`，
standalone home 放 `entity/homes/<user>@<name>/ssh.nix`，密文放各自目录的 `ssh-secrets.yaml`。
entity 调用 `den.aspects.network.ssh.provides` 下的通用构造器，提供自身的 `.provides.ssh`；
客户端显式 include，例如 `den.aspects."aor@turbo-ai".provides.ssh`。
仅定义或 include entity 自身不会自动 include 它提供的连接 aspect。
配置生成、SOPS 分发等实现留在 `trait/network/ssh/`。新增连接身份或客户端差异时见
该目录的 `README.md`。

standalone（`den.homes`）只留给没有 den host 的机器（如集群上的 Ubuntu `aor@turbo-ai`）。
trait 里只对 standalone 成立的配置（自己写 nix.conf、装 HM CLI 等）用
`osConfig == null` 门控。

方向性硬规则：**基线只放真正全体适用的东西，可选部分一律由 entity 加进来，
绝不"全体加 + 个别减"**。Nix 的 module 系统里 include 容易、移除难，一旦基线
塞了可选项，个别机器只能靠 `mkIf` 打补丁。

重新引入 preset 的触发条件（满足其一再考虑）：机器数超过 8–10 台；出现无法从
任何机器属性推导的命名组合（如"公司机 vs 私人机"）；仓库要对外提供可复用入口。

## 1. 四条不变式

**① 属性路径 == 目录路径。** 在 `trait/` 内部，aspect 名是 API、目录是它的物理
地址，逐段一致。移动目录 = 改 API，必须一起改。

**② 同一层的兄弟，必须是同一个问题的答案。** 每个中间目录都要能写出它向下提的
那个问题（见第 2 节的「问：」）。写不出来的层就是杂物筐，删掉。

**③ 一个程序只有一个 owner**，由"关掉它我期待失去什么"决定，而不是由它的实现
形式决定。ghostty 是 GUI 程序，但关掉它是想失去终端 → 归 dev，图形依赖用门控
表达，不用目录表达。

**④ 跨切面维度不进目录树。** 平台、主机角色、系统层/home 层、主题配色、密钥
来源、常驻还是按需——这六样正交于功能分类，一旦建目录就会和功能树打架。表达方式见第 5 节
（按需这一维见第 8 节）。

## 2. trait 结构

顶层问：**这台机器的哪个面向？** 判定顺序从上往下——先问"是不是在配置 nix
自己"，再问"是不是登录之前就要成立"，然后是"是不是别的工具按路径引用的仓"，最后才轮到面向用户的四个。

```
trait/
├── nix/                    问：nix 工具链的哪一部分？
│   ├── nix.nix                 汇总
│   ├── conf.nix                substituters / features / gc / optimise
│   ├── home-manager.nix        集成方式
│   ├── nix-ld.nix
│   └── tool/                   nh / nix-index / nix-output-monitor
│
├── system/                 问：登录之下的哪一层？
│   ├── boot/                   bootloader / kernel / initrd
│   ├── hardware/               显卡 / 音频 / 蓝牙 / 打印机 / 外设
│   ├── platform/               ★ 唯一的平台例外，见 5.1
│   │   ├── nixos.nix
│   │   ├── darwin.nix
│   │   └── wsl.nix
│   ├── locale.nix              时区 / i18n
│   ├── fonts.nix               ★ 终端与桌面共享的资源，故在 system 而非 desktop
│   ├── theme.nix               ★ 同上：stylix，一份 base16 方案给所有程序配色
│   ├── xdg.nix
│   └── power.nix               休眠 / 电源策略
│
├── network/                问：连通性的哪一层？
│   ├── core.nix                hostname / DNS / NetworkManager
│   ├── firewall.nix
│   ├── ssh.nix                 客户端配置与 sshd
│   ├── vpn/                    tailscale / wireguard / 公司 VPN
│   └── proxy/                  ★ host 所有权差异的着力点之一：clash（分流 + 收敛程序）/ ssh-direct
│
├── security/               问：谁能访问什么？
│   ├── secrets/                sops：密钥分发的唯一来源
│   ├── auth.nix                sudo / polkit / PAM / 生物识别
│   ├── agent.nix               gpg-agent / ssh-agent / yubikey
│   └── hardening.nix
│
├── repo/                   问：哪个常驻仓？成员、路径接口、deploy key、缺失检查与补齐程序，术语见 repo.nix
│   ├── infra.nix               基线里的那一个；路径这个事实来自 schema 与 config.lib.repo
│   └── notes.nix               由实体显式 include，并且必须声明可写或只读
│
├── desktop/                问：图形会话的哪一部分？
│   ├── session/                compositor(niri) / display manager / portal
│   ├── shell/                  顶栏 / 通知 / launcher（quickshell + dank）
│   ├── input/                  输入法(fcitx5) / 键鼠 / 手势
│   └── appearance/             主题 / 光标 / 壁纸 / GTK-Qt 一致性
│
├── dev/                    问：你与代码交互的哪一环？
│   ├── shell/                  交互环境：拿到提示符之后改变你敲命令方式的东西
│   │   ├── shell.nix               bash/fish/zsh 本体、通用别名、会话变量
│   │   ├── prompt/                 starship
│   │   ├── terminal/               ghostty / wezterm
│   │   ├── multiplexer/            tmux / zellij / herdr / rex
│   │   └── util/                   带 shell 集成的 CLI：zoxide / atuin / fzf / eza / yazi
│   ├── editor/                 写代码的地方（EDITOR/VISUAL 在 editor.nix 统一定义）
│   │   ├── neovim/                 + _lazyvim/
│   │   ├── helix.nix
│   │   └── vscode.nix
│   ├── lang/                   一个语言或工具链一个叶子：工具链 + LSP + formatter + debugger
│   │   └── nix.nix / clang.nix / python.nix / rust.nix / cuda/ …   （可另有按需的一面，见第 8 节）
│   ├── vcs/                    git / lazygit / gh / delta / 签名
│   └── tool/                   独立 CLI：调用完就结束、不与上面任何一环耦合
│
├── ai/                     问：AI 能力的哪一部分？
│   ├── harness/                agent 程序本体，一个 harness 一个叶子：claude / codex / opencode / pi …
│   ├── account/                订阅账号的保存与切换
│   ├── role/                   与 harness 无关的职责定义，一个 Role 一个叶子
│   ├── skill/                  skill 来源的统一管理，一个来源一个叶子
│   └── automation/             受管 Run：agentctl 程序与运行协议
│
├── app/                    问：这是哪一类日常应用？
│   ├── browser/
│   ├── note/                   obsidian
│   ├── comm/                   聊天 / 邮件
│   ├── media/                  播放器 / 图像 / 音乐
│   └── game/
│
├── service/                问：这台机器常驻提供什么？
│   ├── container.nix           docker / podman daemon
│   ├── remote/                 sunshine / rustdesk
│   ├── storage/                syncthing / nfs / samba
│   ├── web/                    caddy / nginx
│   ├── media/                  jellyfin / *arr
│   ├── monitor/
│   └── backup/
│
├── env/                    问：Env（按需激活的环境）的哪一部分？只做组合，不定义能力，见第 8 节
│   ├── runtime/                把 Env 激活出来的工具与命令：devenv / direnv
│   └── project/                一个代码仓一个 Project
│
└── cli/                    问：`infra` 的哪个领域？定制能力的命令行入口，见第 9 节
    ├── net/                    Clash 分流的查看、选择、调优
    ├── hardware/               计算集群的硬件状态
    ├── env/                    把代码仓绑定到 Project
    ├── repo/                   托管仓的查看、同步、补齐与登记表；按 bare 布局克隆代码仓
    ├── agent/                  受管 Run 的启动、委派与查看
    └── entity/                 把一个 entity 部署到一台机器上；流程程序同时是 flake 应用 `deploy`
```

几处易混边界：

- **`dev/shell/util/` vs `dev/tool/`**：它是否安装 shell 集成（init hook / 补全 /
  别名 / keybind）？是 → util，否 → tool。yazi 带 `y` 函数 → util；jq → tool。
- **开发容器 vs `service/container`**：跑开发容器 → dev；托管常驻服务
  → service。同一个包按用途归属。
- **`desktop/` vs `app/`**：desktop 是会话基础设施（compositor / 外壳 / 输入法），
  app 是你用的软件。niri 属于前者，obsidian 属于后者。

## 3. 单向依赖

```
nix → system → network / security → repo → desktop → dev / ai / app / service → env → cli
```

高层可以消费低层提供的东西（dev 用 `security/secrets` 的密钥、`system/fonts` 的
字体），**低层永远不知道高层存在**——`system/fonts.nix` 里不许出现"因为 nvim
需要所以装 nerd-font"这种理由。

有了这条，共享资源"上移到哪"就没有歧义：上移到所有消费者的共同下游。

## 4. 交叉特性的判定

交叉分三种，解法不同。

**① 假交叉：目的 vs 形式。** 程序同时具有两种属性，但只有一种是它的目的，另一
种是实现形式或前提条件。IDE 是 GUI 应用（形式），但你要的是编辑器（目的）。
→ 按目的归属，形式用门控表达，**不拆**。九成的交叉属于这一类。

**② 真交叉：两套互不相干的配置恰好来自同一个包。** docker（开发容器 vs 托管
服务）、ssh（客户端 vs sshd）、syncthing（守护进程 vs 托盘 GUI）。
判据：这两份配置我会在不同时候、为不同理由去改吗？
→ 按**消费者**拆成两个 trait。**共享一个包不是罪，共享一段配置才是。**

**③ 共享资源：谁都在用、谁都不拥有。** 字体、CA 证书、主题、字典。
→ 上移到所有消费者的共同下游（见第 3 节）。

判定顺序：

1. "关掉它我期待失去什么？"——答案唯一 → 归那里，结束。
2. 答案有两个，但其中一个是前提条件（要有图形/要联网）→ 归目的那边，前提用门控。
3. 答案真是两个平等的目的 → 拆成两个 trait，按消费者划分。
4. 谁都在用、谁都不拥有 → 上移。

判不出来时的 tiebreaker：**看它的配置引用了谁**，配置的引力方向就是归属方向。

### 一个程序横跨多个环时

IDE 把 editor + lang + vcs + ai 打包在一个程序里。此时用第二条原则：

> **分类的单位是"你会一起修改的东西"，不是功能语义。**

vscode 的 extensions 与 settings 整个住在 `dev/editor/vscode.nix`，哪怕里面有
rust-analyzer 和 gitlens。不要为了分类纯洁性切成四份塞进 lang/vcs/ai——那会让
"改一下 IDE"变成翻四个文件。

但底层能力要分开：**程序自己的配置**留在自己的 trait，**被共享的底层工具**归
它自己的 trait，程序只假设它存在。`vscode.nix` 里写 `extensions = [ rust-analyzer ]`，
不写 `packages = [ rustc ]`——rustc 属于 `dev/lang/rust.nix`。

### 案例表

| 东西 | 归属 | 规则 |
|---|---|---|
| vscode / JetBrains | `dev/editor/` | ① 目的是编辑器，GUI 是形式 |
| ghostty | `dev/shell/terminal/` | ① 目的是终端 |
| obsidian | `app/note/` | ① 关掉是失去笔记，不是失去开发能力 |
| firefox（含开发者工具） | `app/browser/` | ① 目的是浏览器 |
| docker | `dev/` + `service/` 各一份 | ② 两套配置，两个消费者 |
| syncthing | `service/storage/` + 托盘归 `app/` | ② 同上 |
| ssh | 客户端 `network/`、sshd `service/` | ② 同上 |
| 字体 | `system/fonts` | ③ 终端与桌面共享 |
| CA 证书 | `security/` | ③ 被网络/浏览器/开发工具共享 |
| 配色（catppuccin） | `system/theme.nix`（stylix） | ③ 各程序不写配色，由 stylix target 生成 |
| 定制能力的命令行入口 | `cli/<领域>/`；让能力成立的动作（clash 的配置收敛、Env 的绑定、常驻仓的补齐）留在能力 trait | ② 入口与能力是两个消费者，见第 9 节 |

## 5. 不该建的目录

这几样将来一定会想建，都不要建：

| 想建的 | 正确位置 |
|---|---|
| `theme/` `catppuccin/` | `system/theme.nix` 一个文件；不要某个 target 时在该程序的 trait 里 `stylix.targets.<name>.enable = false` |
| `darwin/` `wsl/` 作为顶层 | trait 内的 class + `host.distro` / `host.virt` 门控 |
| `server-tools/` `laptop/` | entity 里显式 include |
| `home/` 与 `system/` 两棵平行树 | 同一 trait 内的 `homeManager` / `nixos` class |
| `work/` `personal/` | `host.ownership` 派生的具体开关 + 目录级隔离（见 6） |
| `devenvs/` 或按需环境自己的能力目录 | 同一 trait 内的 `devenv` class（见 8） |

### 5.1 唯一的平台例外：`system/platform/`

边界卡死：**只放"只有这个平台才存在的东西"**（nixos-wsl 模块、darwin 的
`system.defaults`、Linux 特有内核参数），**不放"某个功能在这个平台上的写法"**。

ghostty 在 darwin 用 homebrew 装 —— 这条属于 `dev/shell/terminal/ghostty.nix`，
用 `darwin` class 表达。一旦 `platform/darwin.nix` 里出现 `homebrew.casks`，
分类就开始崩了。

## 6. 门控与选项

**软件配置入口的优先级**：优先通过 home-manager 管理。有对应模块时用
`programs.<name>` / `services.<name>` 完成安装和配置；没有模块时用
`home.packages`。只有软件必须在登录前或没有用户会话时生效、需要系统级集成、
是没有 home-manager 也要能救机的基础工具（vim / curl / git / 基本网络工具），
或目标平台只能由系统层安装时，才使用 NixOS / nix-darwin 的模块或
`environment.systemPackages`。没有这条，`system/` 和 `dev/tool/` 会永远互相渗透。

**门控只回答"装了之后在这个平台/环境上怎么实现"**，不兼职回答"装不装"——后者
是 entity include 的活。

**选项管参数化差异，include 管增量能力：**

- 同一个 trait 在两种环境下取不同值（git 邮箱、代理地址、缓存源）→ 选项 + 门控
- 一整类东西只在某种环境下存在（VPN 客户端、内网 CA）→ entity 里显式 include

**新增 host 选项时，让它当"默认值的来源"，而不是让 trait 直接判断它。**
`host.ownership` 这类笼统属性不该被几十个 trait 直接 `mkIf`，否则第一次遇到例外
就无解。正确做法：

```nix
# schema/config/default.nix —— 由笼统属性推导具体开关
useProxy      = lib.mkDefault (config.ownership == "company");
allowAiAgents = lib.mkDefault (config.ownership == "personal");
```

trait 里写 `lib.mkIf host.useProxy`，不写 `mkIf (host.ownership == "company")`。
每一条都能被单台机器单独推翻，而不破坏整个抽象。

曾经的 `graphical` 是个反例：它铺在 5 个 trait 里当门控，却又只是"这是台桌面机"
的同义反复，最终被整体移除——桌面栈现在纯靠 entity 的 `includes` 决定（哪台机器
include `desktop` / `app`）。真正需要细粒度开关时用下面的 `settings`。

### 6.1 aspect 自带的选项：`settings`

上面那条只适用于**真正跨 trait 的笼统属性**（`role` / `distro` / `virt`）。一个
只有单个 trait 关心的开关不该往 host schema 上堆——它属于那个 trait 自己。

机制（实现见 `meta/aspect-settings/`）：aspect 用 `settings` 声明 `mkOption`，
schema 把整棵 aspect 树按**同样的路径**镜像成一个强类型的 `settings` 选项，实体
填值，aspect 再从注入的 `settings` 参数读回来。

整个特性——保留字、声明侧的 schema 选项、消费侧的 policy 注入——都收在那一个
目录里，并由 import-tree 自动导入；非模块的实现细节放在其 `_lib/` 下。

```nix
# trait 侧：声明 + 消费都在自己文件里
den.aspects.system.power.sleep = {
  settings.neverSleep = lib.mkOption { type = lib.types.bool; default = false; };
  nixos = { settings, ... }: lib.mkIf settings.system.power.sleep.neverSleep { … };
};

# entity 侧：个体差异，写在 entity/hosts/Tobimune/default.nix 的实体声明里
den.hosts.x86_64-linux.Tobimune.settings.system.power.sleep.neverSleep = true;
```

四条硬规则：

- **`settings` 是保留字，不能再有 aspect 叫这个名字。**（`nix.settings` 因此
  改名成 `nix.conf`。）撞名的症状是配置被静默 include 两次。
- **aspect 上的 `settings` 只是声明槽，填值一律走实体路径。** 把值直接写在
  aspect 上（`den.aspects.Tobimune.settings.… = true`）看起来很自然，但那棵镜像
  子树没有任何消费者，惰性求值永远不触发——不报错也不生效。
  `meta/aspect-settings/_lib/lint.nix` 会在求值期把这种写法拦下来，并列出出错路径。
- **不给 `default` = 必填。** 装了这个 aspect 却没给值，直接求值失败——磁盘 ID、
  AS 号这类"必须由机器告诉我"的事实就该这样。有合理全局值的一律给 `default`。
- **`settings` 只能声明在静态 attrset 形态的 aspect 上。** 写成
  `den.aspects.x = { host, ... }: { … }` 的参数化 aspect，生成器看不进函数体。
  需要 `host` 就在 class 那一层要：`nixos = { host, settings, ... }: …`。

取值来源按**谁产出这份配置**决定，不做级联：

| pipeline | 读谁 |
| --- | --- |
| `nixosConfigurations` / `darwinConfigurations`（含内嵌的 home-manager 用户） | `host.settings` |
| `homeConfigurations`（standalone） | `home.settings` |

host 上的开关同时作用于系统层和该 host 的 home-manager 用户；只有 standalone home
需要在 `den.homes` 上单独写。刻意不做 host → standalone home 的级联——den 不会把
host 的值传给 standalone home，硬造一层只会让"这个值到底从哪来"变得不可查。

**工作/个人的边界**（尚未落地，先记判据）：

- 公司的东西泄漏到个人侧有真实后果 → 新增 user（硬隔离，代价是切换摩擦）
- 无后果，但整台机器归公司 → `host.ownership` 属性
- 无后果，只是某些项目属于公司 → 目录级隔离（git `includeIf` + direnv）

公司特有的**内容**（内网域名、代理地址、CA、私有 registry）不进本仓库：开关和
引用点留在这里，内容走私有 flake input 或 sops。

## 7. 文件约定

- 目录 `X/` 的汇总点固定是 `X/X.nix`，**只写 `includes` 和该层所有子节点共享的
  配置**，不装单个程序的包。
- `_name/` 前缀表示**不参与 import-tree 自动导入**。**必须**加前缀的只有含 `.nix`
  的非模块目录——由特性入口显式 `import` 的 Nix helper（`meta/aspect-settings/_lib/`），
  以及可能夹带 `.nix` 的第三方载荷（`_lazyvim/`）。纯非 nix 载荷（dank 的 `dms/`、
  ai 的 skill 载荷目录）本来就不会被导入，不加前缀，目录名直接说明它是什么。
  特性入口本身永远不加 `_`，继续由 import-tree 自动发现。
- **预留槽位**（`terminal/` `prompt/` `multiplexer/` `vpn/` `browser/`）即使只有
  一个文件也建目录——它们是 API 的一部分，加第二个成员时零改动。
  **松散分组**才适用"攒够 3 个再拆目录"。
- 每个 trait 文件开头一行注释写"关掉它你会失去什么"。写不出来 = 归错地方了。
- 仓库路径不要在各文件里各写一遍：home 层有 `repoRoot` 选项（`meta/schema/identity.nix`，默认
  `<home>/repos/Infra`）和 `config.lib.repo.{root,link,path}` helper（`aspects/default/home.nix`）。链回仓库
  工作区的 out-of-store symlink 一律写 `config.lib.repo.link ./相对路径`——模块在仓库里的位置由
  helper 算出来，目录移动时链接自动跟着走。
- 其他常驻仓（如 Notes）的路径同样不手写：读 `config.aor.repo.residents.<登记名>.path`
  （`trait/repo/repo.nix`）。本机没有 include 那个常驻仓时这一项不存在，依赖它的工具自己声明不可用。

## 8. Env：按需激活的环境

Env 完全在 den 内。术语与判据写在 `trait/env/env.nix` 开头，新建 Project 的步骤写在
`trait/env/project/project.nix`，取舍见 `docs/adr/0001`（锁定与工具链）和 `docs/adr/0002`（为什么留在 den 内）。
新增、修改或绑定 Env 之前先读这几处。

实现 Role、受管 Run 或 `infra agent` 时，先读 `docs/adr/0003-managed-agent-execution.md`。
该 ADR 只记录取舍；术语、规则与验收条件写在 `trait/ai/automation/automation.nix` 的开头注释。
Role 经启动参数叠加到原生 harness，`infra agent run` 启动 Main Run（默认 Role 是 orchestrator），
由有委派权的 Main Run 用 `infra agent spawn` 委派其它 Role；流程也由 Role 定义。

```
meta/env-class/            注册 devenv class，把 Project 解析成 flake 输出 devenvModules.<name>
trait/dev/lang/<能力>      homeManager = 常驻的一面（Global Toolchain）；devenv = 按需的一面，选项 aor.env.<能力>.*
trait/env/runtime/         devenv 本体、shell hook、绑定程序（入口是 `infra env bind`）
trait/env/project/<name>/  Project：includes 能力 + 该仓特有配置 + 锁文件与专用脚本
```

边界：

- **「常驻还是按需」是第六个跨切面维度**（接第 1 节不变式 ④），用 class 表达，不建平行的能力目录。
  `trait/env/` 只做组合，不定义能力。
- **`devenv` class 里没有 entity**：不能用 `host` / `user` / `settings`。`{ host, ... }:` 形式的内容会被
  静默丢弃，不报错。
- **常驻与按需两面互不依赖取值**：Env 激活后覆盖 `CC` / `CXX` / `CLANGD_FLAGS` 等变量，常驻一面不需要
  知道 Env 的存在。
- **平台降级归能力**：Project 里不写 `isDarwin` / `isLinux`，需要按模式分支时读能力给出的事实
  （如 `config.aor.env.cuda.buildable`）。
- **锁定以 Infra 为准**：Project 的外部依赖是根 flake 的 input（rev 写死），Python 依赖锁在 Project 目录的
  `uv.lock`；被绑定代码仓里的 `devenv.lock` 是缓存。
- **一个代码仓一个 Project**：在代码仓目录执行 `infra env bind <name>` 绑定，代码仓里不放 devenv 配置文件。
  默认绑定读 switch 时固定的那份 Infra；调试 Env 用 `infra env bind --live <name>` 读工作区。
- **entity 只填参数**：entity 通过 include `den.aspects.env` 获得进入 Env 的能力，可以为 Env 声明的参数
  填值，不增删 Env 的组成，也不控制某个 Env 是否可用。

## 9. cli：定制能力的命令行入口

本仓自己实现的命令统一挂在 `infra <领域> <动作>` 下。术语（领域、动作、控制接口、可用条件）、
取舍的理由、新增领域或动作的步骤写在 `trait/cli/cli.nix` 开头，新增或移动命令之前先读它。

```
trait/cli/cli.nix          分发器 infra：由各领域的动作表生成路由、帮助与 fish 补全
trait/cli/<领域>/          一个领域：动作表 + 在能力之上做查看、选择、调优的程序
trait/<能力>               让能力成立的程序留在这里，经选项 aor.control.<能力> 公开控制接口
```

边界：

- **哪些命令进 `infra`**：能力是本仓实现的，并且由人或 agent 当作入口主动调用。被别的程序按固定名字或
  路径调用的胶水（ssh 的 ProxyCommand、`BROWSER`、harness 的 hook、编辑器找的 wrapper）不进，
  上游工具和只给上游程序套环境变量的启动器也不进。
- **命令归 `cli`，不归能力 trait**：能力 trait 不知道 `cli` 存在，不向它注册；`cli` 读能力 trait
  公开的控制接口。进了 `infra` 的命令不再以别的名字放在 PATH 上。
- **能力与控制的分界**：没有 `cli` 的机器也必须能做到的动作（clash 的配置收敛、Env 的绑定、常驻仓的
  补齐）留在能力 trait，`cli` 只用一行动作转调；在能力之上查看、选择、调优的动作在 `cli/<领域>/` 实现。不依赖其他
  trait 的定制能力（`hardware`、`entity`）整个住在 `cli` 里。
- **控制接口是有类型的值**：能力 trait 声明 `aor.control.<能力>`（`nullOr`，默认 `null`），字段就是它
  对 `cli` 承诺的全部。同一事实两边都要用时只在能力 trait 定义一次，经接口传过去。
- **领域不从 aspect 路径推导**：它是面向使用者的分类，名字跟随仓库术语而不是实现工具（`env` 而不是
  `devenv`）。命令固定两级，不设第三级。
- **`cli` 在基线里，领域自己声明可用条件**：依赖的能力不在或缺配置时，领域标为「本机不可用」并说明
  原因，不靠 `host` 属性或平台判断去猜。各机器上 `infra` 的形状相同。
