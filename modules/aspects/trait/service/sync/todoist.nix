# 提供：Notes 的 Task 笔记与 Todoist 之间的常驻双向同步。未实现，现在是空 aspect，下面是设计与开发计划。
#
# ── 设计 ──────────────────────────────────────────────────────────────────────────────────────
#
# 跑在 Tobimune（NixOS，对 Notes 可写）。只能由一台机器 include：两台同时跑会各自建出重复的任务，
# nix 拦不住这一点。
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
# 「两边都变以笔记为准」管不到那一层。做法是在本机常驻官方的无界面客户端（nixpkgs 的 obsidian-headless，
# `ob sync --continuous`，公测中，需要 Sync 订阅），不依赖 Obsidian 桌面进程。
# 官方文档要求同一台设备上桌面端的 Sync 与无界面 Sync 只用其一，同时开会产生数据冲突。所以本机的 Notes
# 常驻仓只由无界面 Sync 维护，桌面 Obsidian 照常打开这个目录，但不再连接远程库。
# WARN: 桌面端「不连接远程库」是手工状态，nix 管不到；哪天在桌面端重新连上就是两个客户端同步同一个目录。
#
# 实现形态：Python 标准库脚本直接调 Todoist API v1，home-manager 的 systemd user 定时器触发，nixos 一侧
# 给用户开 linger（图形会话不在时照常运行），token 走 sops。查看与启停走 `infra service`
# （status / start / stop / run / log，放 trait/cli/service/，读本服务公开的 aor.control 接口）。
#
# `infra service stop` 是持久暂停：写一个暂停标记文件，单元带 ConditionPathExists=!<标记>。单元是声明式
# 启用的，纯 `systemctl --user stop` 会在下次重启或 switch 时恢复，所以标记是能做到持久的最简单做法。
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
# NOTE: 2026-12-17 写过一版完整草稿（脚本、本 aspect、`infra service`），nix 求值通过，同步逻辑用假的
#   Todoist 接口跑过 11 个场景；未入库，补丁在 Kumeyuri 的 Infra 工作区 .scratch/todoist-sync-impl.patch。
#   没有对真实 Todoist API、真实 systemd 和 Tobimune 的完整构建验证过。
#
# 第 1 段：同步服务与 `infra service`，按下面的顺序做
# TODO: Notes 框架变更（内容已确认，独立的 framework(spec) 提交）：specs/attribute.md 登记 `todoist_id` 与
#   `intake`，lifecycles/task.md 加「从 Todoist 导入」的建立路径，定 Task 模板是否带这两个字段。
# TODO: Notes 框架变更（已确认，同一批）：lifecycles/task.md 第 6 步与 lifecycles/project.md 第 5 步里 Task 的
#   「删除」改成一律移到 60-Archive/，删除只留给建错了的笔记——否则正常收尾会把 Todoist 里的任务彻底删掉，
#   归档一个 Project 还会触发防误删的闸。
# TODO: Notes 框架变更（已确认，同一批）：Task 归档前必须是 `status: done`，未完成的先明确完成或删除；
#   specs/attribute.md 里 task 的 done 补上「含中途放弃，理由写在正文」，与 idea 的 done 同一口径。
# TODO: 以补丁为底稿入库同步脚本与本 aspect（settings：项目名、Task 目录、标签名、间隔），断言本实体对
#   Notes 可写。补丁与上面的设计有三处不一致，入库前改掉并各补测试场景：任务名只从笔记传到 Todoist
#   （按「改名」重写，含全库改写 wiki-link）；两边都不删（按「删除」重写，含闸）；done 的存量笔记不推。
# TODO: 实现 `infra service` 与控制接口，含闸触发后确认继续的动作；.sops.yaml 加本目录密文的规则。
# TODO: 实现无界面 Sync 的常驻单元与登录凭据（OBSIDIAN_AUTH_TOKEN 走 sops），同步单元排在它之后，并能读到
#   它是否健康；补丁里没有这部分。trait/repo/notes.nix 的可写判据（「有 Obsidian 并登录了 Sync」）补上
#   无界面 Sync。
# TODO: 在 Tobimune 上实测桌面端怎么停掉 Sync 才不外溢：「核心插件的启用情况」是跨电脑同步的（Notes 的
#   00-System/Agents/specs/devices.md），直接关 Sync 核心插件可能传到别的电脑；优先试「断开远程库」。
#   同时确认无界面客户端的配置目录同步范围与该文件的表一致，并在该文件登记 Tobimune 的这一例外。
# TODO: 对真实环境验证补丁没覆盖的三项：Todoist API v1、systemd 上的暂停标记、Tobimune 的完整构建。
# TODO: Todoist 建 Work 项目，API token 写进本目录的密文。
# TODO: Tobimune include 本 aspect；首轮先建暂停标记再 switch，`infra service run todoist --dry-run`
#   看过再 start。首轮会给 32-Task/ 里每一篇笔记加一行 todoist_id 并把它们全部推到 Todoist（写本文时
#   23 篇，其中 4 篇 done）。
#
# 第 1 段后半：子任务（主体同步跑稳之后）
# TODO: 按上面的「子任务」实现 checklist 行与子任务的同步，重点测改字、换序、同时增删这几种配对。
#
# 第 1 段后半：重复任务（主体同步跑稳之后，依赖 Notes 先加 Routine 类型）
# TODO: Notes 框架变更（需要用户确认）：30-Work 新增 Routine 类型——目录与编号、模板（含历次执行的查询）、
#   lifecycle、`repeat` 与 `routine` 字段登记、Dashboard 是否显示。
# TODO: 定 Routine 停用（status: done）与暂停在 Todoist 一侧对应什么，以及当次 Task 的 checklist 从哪来。
# TODO: 按上面的「重复任务」实现，同步范围加上 Routine 的目录。
#
# 第 2 段：整理 bot（第 1 段跑稳之后）
# TODO: 定 bot 的权限范围：只改任务名和归属字段，还是也能改写正文。
# TODO: 定触发方式与代码位置。/infra:watch 还没实现（见 trait/ai/automation/automation.nix），先用 systemd
#   拉起非交互的 harness；只处理 `intake: raw` 的笔记。
{
  den.aspects.service.sync.todoist = { };
}
