# 提供：agent 读写 Todoist 的 MCP server（官方本地版），以及它的 API token。
#
# 前半是设计，后半是「计划」：计划逐段做，做完一行删一行，仍然成立的内容改写成说明留下。
# 设计于 2026-12-29 对齐。
#
# ── 设计：任务管理以 Todoist 为准 ─────────────────────────────────────────────────────────────
#
# 术语：
#   任务        Todoist 里的一条任务。任务清单只以 Todoist 为准：建立、排期、改阶段、完成都在那里。
#   Task 笔记   Notes 的 30-Work/32-Task/ 下 `type: task` 的笔记，只是某个任务的执行记录（过程、数据、结论）。
#               有东西要记时才建；很多任务从头到尾没有笔记。
#
# 两边的关系只有一条链接，不做任何自动同步：Task 笔记的 frontmatter 带 `todoist_id`，任务的描述里放回笔记
# 的链接。笔记的 `status` 表示这份记录的状态（active / pending / paused / done），和 Todoist 的完成状态各管各的，
# 名字也可以不同。漂移（Todoist 已完成、笔记还是 active）靠收尾时两边各标一次来避免。
#
# Todoist 的组织：Work 项目用看板布局，分区是「待办 / 进行中 / 阻塞 / 搁置」（阻塞 = 已经做了一部分、继续执行
# 受到阻塞，对应笔记的 `pending`；搁置 = 主动放下，对应 `paused`）；标签表示工作方向，与 Notes 的 Project
# 无关（2026-12-30 改定）：Philo-Algo 算法策略、Philo-Infer 推理框架、Philo-Infra 基础架构；优先级排先后；
# 日期只留给真有期限的任务，不为了让任务显示出来而硬填。
#
# 接入方式：官方的本地版 server（npm 包 @todoist/mcp，命令 todoist-mcp，stdio，读环境变量
# TODOIST_API_KEY，要求 Node ≥ 24；发布的包自带构建好的 dist，打成 nix 包不用自己构建）。包在
# ./_todoist-mcp/package.nix，打包方式、取舍与升级步骤写在那个文件开头。本文件把它登记进 ../mcp.nix 的表，
# Claude 与 Codex 各自渲染；harness 启动的是表生成的包装脚本，它每次启动时从 sops 解出的文件读 token。
#
# token：Todoist 设置 → 集成 → 开发者里的 API token，放同目录 todoist-secrets.yaml 的 `token` 字段，
# 用 aor 的个人 age key 加密（各台机器 home 侧共用这一把，所以多发一台不用重新加密）：
#
#   sops --config modules/aspects/trait/security/secrets/.sops.yaml \
#     modules/aspects/trait/ai/mcp/todoist-secrets.yaml
#
# 解密后的文件留在 sops-nix 的默认位置，不另设固定路径：读它的只有包装脚本，路径从 config 里取。
# Linux 上它由登录时的 sops-nix.service 解出；文件不在或为空时包装脚本报错退出，harness 里看到的是
# server 启动失败。在 Todoist 里重置 token 后改密文、各台 switch 即可，包装脚本每次启动都重新读。
#
# TODOIST_BASE_URL 钉成空串：server 把 token 发到这个地址，而上游 main.js 启动时会用 dotenv 读工作目录的
# .env——harness 在哪个仓里启动，那个仓的 .env 就能把全账号 token 引到别处。dotenv 不覆盖已经存在的变量
# （空串也算存在），上游对空串按没设处理、用官方地址，所以钉空串既挡住 .env，又不用在这里抄一份官方地址。
# 上游的 stdio 入口只读这两个变量；升级包之后要重新核对它读哪些环境变量。
#
# 发到哪些机器：由 entity 显式 include，清单见仓库根 README.md 的设备表（「Todoist MCP」）。Todoist 的个人
# API token 是全账号权限、一个账号只有一个，不能限定项目或只读；turbo-ai 是公司集群，home 在节点本机盘、
# 账号目录在共享盘，所以先不发。
#
# 预期的使用流程（还没打通，见计划第 5 段）：
#   建立  在任意一台机器的 harness 里让 agent 经 MCP 建任务。
#   进行  在某台机器备好工作环境，让 agent 经 MCP 认领任务；执行中 agent 自己按情况更新进度。用户要求
#         记录某些信息时，agent 在同一台机器的 Notes 里建 Task 笔记并与任务互相链接——所以那台机器要
#         既有本 MCP、又对 Notes 可写。
#
# 被否：
#   - Notes 的 Task 笔记与 Todoist 双向同步（2026-12-18 上线，2026-12-29 下线；原实现在 git 历史的
#     trait/service/sync/todoist.nix）。任务由笔记派生，Todoist 里只有平铺的标题，描述、优先级、分区、
#     子任务都用不上；无日期的任务没有像样的展示；子任务、重复任务、整理 bot 三块还要在 Notes 里重造一遍
#     Todoist 原生就有的东西。
#   - 只保留「Todoist 完成 → 笔记改 done」的单向同步。仍要一个常驻脚本，换来的只是少一次手工标记。
#   - 每个任务必有一篇笔记。新建任务会生成空笔记，同步也因此删不掉。
#   - 整个 Task 连正文搬进 Todoist。指向论文与 Project 的 wiki-link 会断，执行记录没有地方引用。
#   - 标签表示所属的 Notes Project。两边除了一条链接已经没有关系，任务多数没有笔记，也就没有 Project 可读。
#   - 分区放 Project 归属、阶段用标签。无日期的任务「现在在做什么」要切到过滤器才看得到。
#   - 托管版 server（https://ai.todoist.net/mcp，浏览器 OAuth）由各 harness 自己接。每台机器每个 harness
#     手工接一次，nix 管不到；没有浏览器的机器接不上。它不用分发全账号 token 这一点更好，turbo-ai 的
#     凭据问题可以回头再看它。
#   - 用 npx 临时拉包。每次启动依赖网络，版本不锁。
#
# ── 计划 ──────────────────────────────────────────────────────────────────────────────────────
#
# 2026-12-29 核对过一次实际状态，计划按核对结果重排。顺序有讲究：先停旧同步（第 1 段），之后才能删笔记、
# 整理 Todoist；先整理 Todoist（第 3 段）再改 Notes（第 4 段）。提交由用户发话再做。
#
# 第 1 段（旧同步下线）已做完：2026-12-30 Tobimune switch 后 todoist-sync 的 timer 与 service 都没了，本机状态
# 已清。
#
# 第 2 段：各台部署 MCP 并验证（Kumeyuri、Tobimune 已于 2026-12-30 部署：token 已解出，Claude 里 Connected，
# Codex 里 enabled，能列出 Work 项目的任务；update-tasks 改分区、清标签实测可用）
# TODO: Enten 的 home 侧此前没有任何 sops secret：switch 前确认它有 ~/.config/sops/age/keys.txt，switch 后在
#   Claude 与 Codex 里各验一次能列出 Work 项目的任务。
# TODO: Magatsumi 同上。
# NOTE: Enten 与 Magatsumi 从 Kumeyuri 经 ssh 连不上（一台解析不到主机名，一台超时），要到本机上做。
# NOTE: Tobimune 的 sudo 要密码，agent 经非交互 ssh 做不了 switch；提示等几分钟没人输入会超时退出。
# TODO: 对 update-tasks 实测写描述、设优先级（改分区与标签已测过；add-tasks 带描述建任务也可用）。
# TODO: 确认受管 Run 里是否出现了 todoist 这个 server。「受管 Run 要不要带 MCP」还没有决定（../mcp.nix 的
#   TODO）；按启动说明带 Role 的受管 Run 应当两边都不带，其中 Claude 一侧没有实测（见那条 TODO）。
#
# 第 3 段（Todoist 一次性整理）已做完（2026-12-30）：Work 项目是看板布局，建了「待办 / 进行中 / 搁置」三个分区，后来又加了「阻塞」；笔记还在的 13 条任务按笔记
# 的 status 归了分区（12 条待办、1 条进行中），`active` 标签已从任务上去掉。
# 笔记已删的 8 条旧任务按用户的意思全部删除，另建 4 条没有笔记的新任务放进「待办」。
# 17 条任务都贴了方向标签（归类是 agent 按标题判断的，用户可在 Todoist 里直接改）。本段做完。
#
# 第 4 段（Notes 一侧）已做完（2026-12-30，Notes 的两个提交，已推送）：
#   - Task 笔记全部删除：先删 12 篇，又把剩下 13 篇的内容搬进对应任务的描述后删掉。32-Task/ 现在是空的。
#   - 规范改成「任务清单以 Todoist 为准，有过程要记才建笔记」：specs/attribute.md（task 的 status 去掉 todo、
#     加 pending，todoist_id 改为建笔记时填，取消 intake 与 task 上的 due）、lifecycles/task.md、
#     30-Work/.spec/spec.md、Task 模板、Dashboard 及其 spec 与样式片段、note-state 插件的值域表。
#     Dashboard 的查询与插件的新命令已在运行中的 Obsidian 上实测过。
#
# 第 5 段：打通使用流程（不急）
# TODO: 定 agent 认领任务与自动更新进度的约定：认领怎么表示（移到「进行中」、加评论还是指派），进度写在
#   哪（评论、子任务勾选还是描述），哪些改动要先问用户。定下来后决定它是 skill、Role 的说明还是 Notes 的
#   lifecycle。受管 Run 里只有高层 Role 带本 server（原则与待办见 ../role/role.nix 的「能力逐 Role 点名」）。
# TODO: 在 Notes 的 lifecycles/task.md 写下 agent 建 Task 笔记并与任务互相链接的步骤（从任务读归属、
#   跑关联检查、笔记命名、链接的格式）。
# TODO: turbo-ai 怎么拿到 Todoist：单独的 Todoist 账号、经个人机器中转、还是改用托管版的 OAuth。
# TODO: turbo-ai 对 Notes 只读，在那里执行的任务的记录写到哪；与上一条一起定。
# TODO: 补一个只读的核对命令（列出 todoist_id 对应的任务已完成、笔记却不是 done 的），放 `infra` 下；
#   等漂移真的成为麻烦再做。
{ den, ... }:
{
  den.aspects.ai.mcp.todoist = {
    includes = [
      den.aspects.ai.mcp
      den.aspects.security.secrets
    ];

    homeManager =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        secret = "ai/mcp/todoist/api-key";
      in
      {
        sops.secrets.${secret} = {
          sopsFile = ./todoist-secrets.yaml;
          key = "token";
        };

        aor.agent.mcp.todoist = {
          command = lib.getExe (pkgs.callPackage ./_todoist-mcp/package.nix { });
          env.TODOIST_BASE_URL = "";
          envFiles.TODOIST_API_KEY = config.sops.secrets.${secret}.path;
        };
      };
  };
}
