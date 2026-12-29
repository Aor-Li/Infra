# 提供：agent 读写 Todoist 的 MCP server（官方本地版），以及它的 API token。
#
# 还没实现：本文件现在只有设计与计划（2026-12-29 对齐），按最后的「计划」逐段做，做完一行删一行，
# 仍然成立的内容改写成说明留下。
#
# ── 设计：任务管理以 Todoist 为准 ─────────────────────────────────────────────────────────────
#
# 术语：
#   任务        Todoist 里的一条任务。任务清单只以 Todoist 为准：建立、排期、改阶段、完成都在那里。
#   Task 笔记   Notes 的 30-Work/32-Task/ 下 `type: task` 的笔记，只是某个任务的执行记录（过程、数据、结论）。
#               有东西要记时才建；很多任务从头到尾没有笔记。
#
# 两边的关系只有一条链接，不做任何自动同步：Task 笔记的 frontmatter 带 `todoist_id`，任务的描述里放回笔记
# 的链接。笔记的 `status` 表示这份记录的状态（active / paused / done），和 Todoist 的完成状态各管各的，
# 名字也可以不同。漂移（Todoist 已完成、笔记还是 active）靠收尾时两边各标一次来避免。
#
# Todoist 的组织：Work 项目用看板布局，分区是「待办 / 进行中 / 搁置」；所属的 Notes Project 用标签表示；
# 优先级排先后；日期只留给真有期限的任务，不为了让任务显示出来而硬填。
#
# 接入方式：官方的本地版 server（npm 包 @todoist/mcp，命令 todoist-mcp，stdio，读环境变量
# TODOIST_API_KEY，要求 Node ≥ 24；发布的包自带构建好的 dist，打成 nix 包不用自己构建）。包在
# ./_todoist-mcp/package.nix（`pkgs.callPackage ./_todoist-mcp/package.nix { }`，可执行文件是
# bin/todoist-mcp），打包方式、取舍与升级步骤写在那个文件开头。token 走 sops，经 ../mcp.nix 的表登记，
# 各 harness 渲染。
#
# 发到哪些机器：由 entity 显式 include，现在是 Enten、Magatsumi、Kumeyuri、Tobimune。Todoist 的个人
# API token 是全账号权限、一个账号只有一个，不能限定项目或只读；turbo-ai 是公司集群，home 在节点本机盘、
# 账号目录在共享盘，所以先不发。
#
# 预期的使用流程（还没打通，见计划第 4 段）：
#   建立  在任意一台机器的 harness 里让 agent 经 MCP 建任务。
#   进行  在某台机器备好工作环境，让 agent 经 MCP 认领任务；执行中 agent 自己按情况更新进度。用户要求
#         记录某些信息时，agent 在同一台机器的 Notes 里建 Task 笔记并与任务互相链接——所以那台机器要
#         既有本 MCP、又对 Notes 可写。
#
# 被否：
#   - Notes 的 Task 笔记与 Todoist 双向同步（2026-12-18 上线，本次下线；原实现在 git 历史的
#     trait/service/sync/todoist.nix）。任务由笔记派生，Todoist 里只有平铺的标题，描述、优先级、分区、
#     子任务都用不上；无日期的任务没有像样的展示；子任务、重复任务、整理 bot 三块还要在 Notes 里重造一遍
#     Todoist 原生就有的东西。
#   - 只保留「Todoist 完成 → 笔记改 done」的单向同步。仍要一个常驻脚本，换来的只是少一次手工标记。
#   - 每个任务必有一篇笔记。新建任务会生成空笔记，同步也因此删不掉。
#   - 整个 Task 连正文搬进 Todoist。指向论文与 Project 的 wiki-link 会断，执行记录没有地方引用。
#   - 分区放 Project 归属、阶段用标签。无日期的任务「现在在做什么」要切到过滤器才看得到。
#   - 托管版 server（https://ai.todoist.net/mcp，浏览器 OAuth）由各 harness 自己接。每台机器每个 harness
#     手工接一次，nix 管不到；没有浏览器的机器接不上。它不用分发全账号 token 这一点更好，turbo-ai 的
#     凭据问题可以回头再看它。
#   - 用 npx 临时拉包。每次启动依赖网络，版本不锁。
#
# ── 计划 ──────────────────────────────────────────────────────────────────────────────────────
#
# 顺序有讲究：先停同步（第 1 段），之后归档笔记、整理 Todoist 才不会被脚本干扰。归档本身对旧脚本是安全的
# （它把「移到 60-Archive/」当成停止同步、不改 Todoist），但删笔记不是。提交由用户发话再做。
#
# 第 1 段：Infra 下线同步
# TODO: 删掉 trait/service/sync/ 下的 todoist.nix、todoist-sync.py、todoist-sync-test.py；Tobimune 的
#   includes 里把 service.sync.todoist 换成 service.sync.obsidian（无界面 Obsidian Sync 保留：Tobimune
#   因它才对 Notes 可写，agent 要就地写 Task 笔记）。`infra service` 与控制接口保留，只剩 obsidian 一项。
# TODO: 改掉仍在提 Todoist 同步的注释：service/sync/sync.nix（「问」下的子节点列表）、
#   service/sync/obsidian.nix（「给谁用」那一段，改成给在后台或由 agent 读写 Notes 的场景）、
#   trait/service/service.nix、trait/cli/service/、README.md 的设备表；用 grep -ri todoist 兜底。
# TODO: Tobimune 上 switch 后确认 todoist-sync 的 timer 与 service 都没了，清掉本机状态
#   ~/.local/state/infra/todoist-sync/ 与 ~/.config/infra/todoist-token。
#
# 第 2 段：Infra 接入 MCP
# TODO: 实现 ../mcp.nix 的表与 Claude、Codex 两个 harness 的渲染（见那里的 TODO）。
# TODO: 把 service/sync/todoist-secrets.yaml 搬到本目录（密文不用重新加密，.sops.yaml 的路径规则要核对），
#   在这里声明 sops secret 并往表里登记 todoist：启动包装脚本从 token 文件读出 TODOIST_API_KEY。
# TODO: Enten、Magatsumi、Kumeyuri、Tobimune 显式 include ai.mcp.todoist；README.md 的设备表同步。
# TODO: 每台 switch 后在 Claude 与 Codex 里各验一次：能列出 Work 项目的任务。对 update-tasks 实测改分区、
#   贴标签、写描述、设优先级（对齐时只读过源码的参数表，没调过）。
#
# 第 3 段：Notes 一侧（另一个仓，动手前把改动清单给用户确认）
# TODO: 32-Task/ 下现有 25 篇 Task 笔记原样整批移到 60-Archive/，frontmatter 不改，只补
#   `archived: 2026-12-29`；不合并进 Project 主文件。这是一次例外的手动重构：现行规则要求归档前是 done，
#   这批里 21 篇不是，保留原状态是为了之后筛选时看得出哪些没做、哪些做到一半。Dashboard 与 Project 页的
#   查询限定在 30-Work 下，不用改。
# TODO: 重写 00-System/Agents/lifecycles/task.md：建立与开做改成「任务在 Todoist，有过程要记时才建笔记，
#   建时填 todoist_id 并把笔记链接写进任务描述」；去掉「从 Todoist 导入」；「一律归档不删除」的理由
#   （删笔记会连带删 Todoist 任务）已不成立，改写；记下上一条的例外归档。
# TODO: 改 00-System/Agents/specs/attribute.md：task 的 `status` 去掉 `todo`；`todoist_id` 改为建笔记时由人
#   或 agent 填写；取消 `intake` 与 task 上的 `due`。模板、Dashboard 里对 `todo` 的处理一并核对。
#
# 第 3 段后半：Todoist 一次性整理（MCP 可用之后，与用户逐条过）
# TODO: Work 项目改看板布局，建「待办 / 进行中 / 搁置」三个分区；现有任务逐条由用户决定保留还是移除。
#   保留的：按归档笔记的原 status 归到分区（todo → 待办，active → 进行中，paused → 搁置），按原 project
#   贴归属标签，去掉 `active` 标签，描述里链回归档笔记。做完后删掉 `active` 标签本身。
#
# 第 4 段：打通使用流程（不急）
# TODO: 定 agent 认领任务与自动更新进度的约定：认领怎么表示（移到「进行中」、加评论还是指派），进度写在
#   哪（评论、子任务勾选还是描述），哪些改动要先问用户。定下来后决定它是 skill、Role 的说明还是 Notes 的
#   lifecycle，以及受管 Run 要不要带 MCP（../mcp.nix 的 TODO）。
# TODO: 在 Notes 的 lifecycles/task.md 写下 agent 建 Task 笔记并与任务互相链接的步骤（从任务读归属、
#   跑关联检查、笔记命名、链接的格式）。
# TODO: turbo-ai 怎么拿到 Todoist：单独的 Todoist 账号、经个人机器中转、还是改用托管版的 OAuth；同时它对
#   Notes 只读，在那里执行的任务的记录写到哪也要一起定。
# TODO: 补一个只读的核对命令（列出 todoist_id 对应的任务已完成、笔记却不是 done 的），放 `infra` 下；
#   等漂移真的成为麻烦再做。
{ }
