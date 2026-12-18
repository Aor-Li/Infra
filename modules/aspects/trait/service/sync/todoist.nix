# 提供：Notes 的 Task 笔记与 Todoist 之间的常驻双向同步。子任务与重复任务还没实现（见最后的计划）。
#
# ── 设计 ──────────────────────────────────────────────────────────────────────────────────────
#
# 跑在 Tobimune（NixOS，对 Notes 可写；不可写的实体 include 它会求值失败）。只能由一台机器 include：
# 两台同时跑会各自建出重复的任务，nix 拦不住这一点。
#
# 一边是 <Notes>/30-Work/32-Task/ 下全部 `type: task` 的笔记，另一边是 Todoist 的 Work 项目里的顶层任务。
# 两边靠笔记 frontmatter 的 `todoist_id` 一一对应。生活类条目等 Notes 里定了存放位置再加。
#
#   笔记                        Todoist
#   文件名                  ↔   任务名
#   status: done            ↔   完成
#   status: active          ↔   带 `active` 标签
#   status: todo / paused   ↔   未完成且没有标签
#   due                     ↔   截止日期
#   正文顶层的 `- [ ]` 行    ↔   子任务（文字、勾选、增删）
#   正文其余部分                不同步
#
# 原则：表里的每一项，以及新建，都是双向的，在哪一边操作都会传到另一边。
#
# 改名：文件名就是任务名。Todoist 里改名时脚本给笔记改名，并自己完成 Obsidian 改名时做的事——改正文的
# 一级标题，改写全库指向它的 wiki-link（`[[名]]`、`[[名|别名]]`、`[[名#小节]]`、`![[名]]`；本库的链接只写
# 笔记名不带路径）。在库外改名而不改链接会让链接断开，所以这一步不能省。任务名里文件名不允许的字符按固定
# 规则替换，替换后的名字作为笔记一侧的修改传回 Todoist；与已有笔记重名时不建、不改，只提示。
#
# 子任务：脚本只改写正文里顶层的 checklist 行，其余正文不碰。「行 ↔ 子任务 id」的对应存在本机状态里，
# 不往笔记里写标记；某一行文字变了时按位置配对，否则改一个字会变成删一条再建一条。checklist 变长时脚本
# 不提示也不升格为 Project。
#
# 重复任务：Notes 新增类型 Routine（暂定名，30-Work 下单文件），一篇代表一件重复的事，和 Todoist 的重复任务
# 一一对应：它带 `todoist_id` 与 `repeat`（Todoist 的重复规则原文，两边都能改），文件名 ↔ 任务名。每次执行是
# 一篇普通的 Task，文件名带当次日期，用 `routine` 字段指回去，自己不带 todoist_id；Routine 里用查询列出历次
# 执行。任一边完成当前这一次：笔记留在 done，Todoist 把日期推到下一次，脚本按新日期建下一篇 Task，并带上
# Routine 的 `project` / `area`。日期全部由 Todoist 推算，脚本不自己算。
#
# 删除：
#   Todoist 里删除任务，或把它移出 Work 项目   →  删除笔记（Sync 的版本历史和 git 账本里可以找回）
#   笔记被删除                                →  删除 Todoist 任务（不可恢复，受下面的闸约束）
#   笔记移到 60-Archive/                      →  这一对停止同步，不改 Todoist
# 归档不改 Todoist，是因为 Notes 的规则要求 Task 归档前必须是 `status: done`（中途放弃也算完成的一种），
# 完成已经由状态同步传过去了。归档的笔记不是 done 属于违规，只提示。
# 笔记从 32-Task/ 消失时按 todoist_id 在全库找：找得到是归档，找不到才是删除。
# 防误删的闸：无界面 Sync 不健康时这一轮不执行任何删除；一轮内要删的 Todoist 任务超过 3 个就整轮暂停并提示，
# 由 `infra service` 确认后继续——防的是 Sync 出故障、目录看起来变空时把 Todoist 清空。
#
# 存量：首轮把 32-Task/ 里没有 todoist_id 的笔记全部推到 Todoist，包括已经 done 的（建好后立刻标为完成，
# Todoist 里的完成时间因此是上线那天而不是实际完成的日期）。两边从一开始就完全对应，后续处理不用分情况。
#
# 每一轮对每一对做三方对比（上一轮记下的两边的值存在本机状态目录，不进库）：只有一边变了就传给另一边，
# 两边都变以笔记为准。Todoist 里新建的任务直接建成 32-Task/ 下的 Task 笔记，不经过 Inbox，带
# `intake: raw`；整理 bot 处理归属与措辞后改成 `refined`，任务名的变化再由同步传回 Todoist。
#
# Notes 的内容归 Obsidian Sync 所有（见 trait/repo/notes.nix），所以脚本读写的目录必须有 Sync 常驻：
# 否则它读到的是旧笔记，写下的改动传不出去，等 Sync 恢复时同一篇笔记两边都改过，由 Sync 自己合并，
# 「两边都变以笔记为准」管不到那一层。做法是在本机常驻官方的无界面客户端，不依赖 Obsidian 桌面进程；
# 单元、登录步骤与取舍在同目录 obsidian.nix，本 aspect include 它。
#
# 实现形态：Python 标准库脚本（同目录 todoist-sync.py，一轮的步骤与本机状态的格式写在它的开头）直接调
# Todoist API v1，home-manager 的 systemd user 定时器触发，nixos 一侧给用户开 linger（图形会话不在时照常
# 运行），token 走 sops。查看与启停走 `infra service`（trait/cli/service/，读 sync.nix 声明的控制接口；
# 持久暂停的机制也写在 sync.nix）。场景测试在 todoist-sync-test.py，用假的 Todoist 接口，改脚本后跑一遍：
#
#   python3 modules/aspects/trait/service/sync/todoist-sync-test.py
#
# 本机状态在 ~/.local/state/infra/todoist-sync/：state.json 是上一轮两边的值，gate.json 是闸触发后等待
# 确认的删除。删掉 state.json 不会造成重复，下一轮按 todoist_id 重新对上，两边不一致的地方以笔记为准。
#
# 闸比上面「删除」一节写的宽一点：上限按两个方向合计（删笔记 + 删 Todoist 任务），因为 token 换成别的
# 账号、或 Work 项目被整个清空时，危险的是反方向——库里的 Task 笔记会被当成「Todoist 里已删除」。
# 「Todoist 里已删除」只由对那一个任务的单独查询认定，不从列表里没有它推断。
#
# 完成后又被删除的 Todoist 任务不会带走笔记：完成的任务本来就不在活动列表里，脚本分不清它后来有没有被删。
#
# token：Todoist 设置 → 集成 → 开发者里的 API token，放同目录 todoist-secrets.yaml 的 `token` 字段：
#
#   sops --config modules/aspects/trait/security/secrets/.sops.yaml \
#     modules/aspects/trait/service/sync/todoist-secrets.yaml
#
# 被否：
#   - Obsidian 的 Todoist 插件。它们同步的是带 `#todoist` 的任务行而不是笔记，依赖 Obsidian 进程常驻，
#     并且会随 Obsidian Sync 在每台电脑上启用，等于多台机器同时同步。
#   - 经 20-Inbox 中转。双向同步要多一次「分流时带上 todoist_id」的纪律，漏掉就产生重复任务。
#   - 重复任务用一篇笔记表示，完成后由脚本改回 todo。历次执行的正文和完成日期留不下来。
#   - 重复任务建成 Project。Project 的定义是有完成态；Task 的 `project` 至多填一个，重复任务就没法再归属
#     真正的 Project。
#   - 不建容器，重复规则放在 Task 上由下一篇继承。Obsidian 里没有一处能看到整体的执行记录。
#   - 复用 `status` 表示是否整理过。它由 Note State 插件管，和处理状态是两回事。
#   - 只在 Obsidian 桌面进程运行时才同步。不用多一个常驻组件，但 Obsidian 关着时 Todoist 的新任务进不来。
#   - 不管 Sync、接受偶发的合并冲突。frontmatter 可能被合坏。
#   - 无界面 Sync 另维护一份独立副本，脚本只读写副本。桌面端不用动，但本机多一份 Notes，
#     脚本的改动要经 Sync 绕一圈才到桌面端。
#
# ── 计划 ──────────────────────────────────────────────────────────────────────────────────────
#
# 第 1 段：上线（代码已入库，下面是只能在真实环境里做的事，按顺序）
# TODO: Todoist 建 Work 项目，API token 写进本目录的密文（现在是加密的占位值 REPLACE_ME，脚本读到它会
#   直接退出）。
# TODO: Tobimune 上登录并接好无界面 Sync（步骤在 obsidian.nix 开头），桌面端断开远程库。
# TODO: 首轮：`infra service run todoist --dry-run` 看过再 `infra service start todoist`。首轮会给 32-Task/
#   里每一篇笔记加一行 todoist_id 并把它们全部推到 Todoist（2026-12-18 是 24 篇，其中 4 篇 done）。
# TODO: 对真实接口核对 todoist-sync.py 开头 NOTE 里的三处假设，核对完删掉这条和那个 NOTE。
#
# 第 1 段后半：子任务（主体同步跑稳之后）
# TODO: 按上面的「子任务」实现 checklist 行与子任务的同步，重点测改字、换序、同时增删这几种配对。
#
# 第 1 段后半：重复任务（主体同步跑稳之后，依赖 Notes 先加 Routine 类型）
# TODO: Notes 框架变更（需要用户确认）：30-Work 新增 Routine 类型——目录与编号、模板（含历次执行的查询）、
#   lifecycle、`repeat` 与 `routine` 字段登记、Dashboard 是否显示。
# TODO: 定 Routine 停用（status: done）与暂停在 Todoist 一侧对应什么，以及当次 Task 的 checklist 从哪来。
# TODO: 按上面的「重复任务」实现，同步范围加上 Routine 的目录。现在项目里的重复任务和子任务整个被忽略。
#
# 第 2 段：整理 bot（第 1 段跑稳之后）
# TODO: 定 bot 的权限范围：只改任务名和归属字段，还是也能改写正文。
# TODO: 定触发方式与代码位置。/infra:watch 还没实现（见 trait/ai/automation/automation.nix），先用 systemd
#   拉起非交互的 harness；只处理 `intake: raw` 的笔记。
{ den, lib, ... }:
{
  den.aspects.service.sync.todoist = {
    includes = [
      den.aspects.service.sync
      den.aspects.service.sync.obsidian
      den.aspects.security.secrets
    ];

    settings = {
      project = lib.mkOption {
        type = lib.types.str;
        default = "Work";
        description = "参与同步的 Todoist 项目名，必须正好有一个同名项目。";
      };
      taskDir = lib.mkOption {
        type = lib.types.str;
        default = "30-Work/32-Task";
        description = "Task 笔记所在目录，相对 Notes 根。新笔记建在这里。";
      };
      archiveDir = lib.mkOption {
        type = lib.types.str;
        default = "60-Archive";
        description = "归档目录，相对 Notes 根；笔记移到这里后那一对停止同步。";
      };
      label = lib.mkOption {
        type = lib.types.str;
        default = "active";
        description = "表示「进行中」的 Todoist 标签名。";
      };
      everyMinutes = lib.mkOption {
        type = lib.types.ints.between 1 30;
        default = 5;
        description = "每隔几分钟同步一轮。";
      };
      deleteLimit = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 3;
        description = "一轮内不经确认最多删除几项（两个方向合计），超过则整轮暂停。";
      };
    };

    nixos =
      { host, ... }:
      {
        users.users = lib.genAttrs (lib.attrNames host.users) (_: {
          linger = true;
        });
      };

    homeManager =
      {
        config,
        lib,
        pkgs,
        settings,
        ...
      }:
      let
        cfg = settings.service.sync.todoist;
        hasNotes = config.aor.repo.residents ? Notes;
        notes = config.aor.repo.residents.Notes;
        obsidian = config.aor.control.service.obsidian;
        stateDir = "${config.xdg.stateHome}/infra/todoist-sync";
        pauseFile = "${stateDir}/paused";
        tokenFile = "${config.xdg.configHome}/infra/todoist-token";

        sync = pkgs.writers.writePython3Bin "todoist-sync" { flakeIgnore = [ "E501" ]; } (
          builtins.replaceStrings [ "@config@" ] [
            (builtins.toJSON {
              inherit (cfg)
                project
                taskDir
                archiveDir
                label
                deleteLimit
                ;
              inherit stateDir tokenFile;
              vault = notes.path;
              vaultName = baseNameOf notes.path;
              syncUnit = obsidian.unit;
              api = "https://api.todoist.com/api/v1";
            })
          ] (builtins.readFile ./todoist-sync.py)
        );

        paused.ConditionPathExists = "!${pauseFile}";
      in
      {
        assertions = [
          {
            assertion = hasNotes && notes.access == "rw";
            message = "service.sync.todoist 要写 Notes：本实体需要 include repo.notes 并声明 access = \"rw\"。";
          }
        ];

        # 固定路径：前台试跑与 systemd 单元读同一个文件
        sops.secrets."service/sync/todoist/token" = {
          sopsFile = ./todoist-secrets.yaml;
          key = "token";
          mode = "0400";
          path = tokenFile;
        };

        systemd.user.services.todoist-sync = {
          Unit = paused // {
            Description = "Notes 与 Todoist 的一轮同步";
            After = [
              "sops-nix.service"
              obsidian.unit
            ];
          };
          Service = {
            Type = "oneshot";
            # 脚本要调 systemctl 看无界面 Sync 是否在运行
            Environment = "PATH=${lib.makeBinPath [ pkgs.systemd ]}";
            ExecStart = lib.getExe sync;
          };
        };

        # 用日历时刻而不是 OnUnitInactiveSec：上一轮失败或被暂停标记挡住之后，定时器照样按时再触发
        systemd.user.timers.todoist-sync = {
          Unit = paused // {
            Description = "定时同步 Notes 与 Todoist";
          };
          Timer.OnCalendar = "*:0/${toString cfg.everyMinutes}";
          Install.WantedBy = [ "timers.target" ];
        };

        aor.control.service.todoist = {
          about = "Notes 的 Task 笔记与 Todoist 的 ${cfg.project} 项目双向同步";
          timer = "todoist-sync.timer";
          unit = "todoist-sync.service";
          inherit pauseFile;
          run = lib.getExe sync;
          confirm = [
            (lib.getExe sync)
            "--confirm"
          ];
        };
      };
  };
}
