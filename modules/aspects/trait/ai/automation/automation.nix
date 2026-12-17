# 提供：受管 Run——`infra agent` 背后的程序 agentctl 与运行协议。
#
# 状态：第 1 至 8 片已实现，Claude 和 Codex 均已通过真实三层委派验收。分层验收结果见分片表。
#
# 保留原生 `claude`、`codex` 入口，另外提供 `infra agent`。计划、分工和结果处理由 Main Run 里的模型决定；
# 程序只负责启动、记录、互斥和回收。框架只补上 harness 原生做不到的四件事：跨 harness 的 Role、与开发环境
# 组合、独立于对话的记录、在 Rex 里可见可接管的委派。其余一律沿用原生行为，受管 Run 与用户日常的
# `claude`、`codex` 只差 Role 声明的部分。
#
# ── 术语 ──────────────────────────────────────────────────────────────────────────────────────
#
# Role            与 harness 无关的职责定义，见 trait/ai/ai.nix。
# Run             一次 harness 执行，有编号、状态和自己的 Rex pane。
# Main Run        由 `infra agent run` 启动的 Run，每个 Job 一个，是用户对话的对象。它是位置，不是角色：
#                 默认 Role 是 orchestrator，也可以是别的。
# Delegated Run   由 `infra agent spawn` 启动的 Run，上级记在 parent。
# Job             一次 `infra agent run` 建立的身份，对应一段 Main Run 的对话。不对应专用的 Rex session。
# Root            带 Role 的 Job 所属的检出顶层；仓外取启动目录，记录放在 <Root>/.infra-agent/。Root 之间不允许嵌套。
# Workdir         一个 Run 启动所在的目录，可以是 Root 下任意目录。
# 占用登记        记在 <Root>/.infra-agent/ 的登记：哪个 Run 正以读或写的方式使用这个 Root。只决定新的
#                 Delegated Run 能否启动，不限制任何进程读写文件。
#
# 位置类术语一律用英文。避免使用：Session（只指 Rex session 和 harness 自己的会话）、总控、coordinator、
# worker、租约、Target、AgentEnv、Workflow（与 Claude Code 内置工具重名）。
#
# ── 委派 ──────────────────────────────────────────────────────────────────────────────────────
#
# 委派权来自 Role 的 `delegates`。Delegated Run 再委派还要求账号和 harness 支持。
# harness 内置的子 agent 和内置 Workflow 工具默认对所有 Role 可用，短任务不必外部化；Role 的
# `subagents = false` 关掉它们（Claude 去掉工具，Codex 只能写进说明，见各自的 .nix）。
# 调用者是谁，由程序在启动 Run 时写入的 Run 编号判断。
#
# 三个计数护栏，默认值放本 aspect 的 settings：
#   一个 Job 同时存活的 Delegated Run   6    回报过但还没 close 的也算：它的进程还在
#   一个 Run 的轮次                      5
#   一个 Job 的累计委派次数             30    spawn 和每个新的一轮各算一次
# 触发时 spawn / send 拒绝，要求先向用户说明并取得同意；同意后带 --over-limit 重试，记入 journal。
# 深度另有硬上限 maxDepth（默认 3，直接子 Run 是第 1 层）。
# 程序无法验证同意。订阅账号下无法按金额设上限（--max-budget-usd 只对非交互模式有效）。
#
# ── 协议与 Role ───────────────────────────────────────────────────────────────────────────────
#
# 流程随 Role 启动。feature 保持目标和验收标准在本 Run 的 spec.md，并按实现、审阅、交付推进。
# feature 可直接用 run --role feature 启动，也可由 orchestrator 委派到支持中间层的环境。
# Role 的说明只写职责。只读 Role 的 delegates 必须为空，求值期检查；只读的拆分用 harness 内置的子 agent。
# 运行协议分两段。向下的正文在本 aspect，和各 harness 自己的等待方式一起接在有委派权的 Role 说明后。
# 向上的回报规则由 spawn 放进初始输入，和 Root、Workdir、本 Run 的目录、票据一起送达。
# Main Run 向用户交付，Delegated Run 用 report 回报。--bare 不带 Role 或运行协议。
# r1 是 Main Run 的目录，具有与 Delegated Run 相同的材料位置；它没有轮次、没有占用登记，不计入存活数量。
#
# ── 互斥与工作区 ──────────────────────────────────────────────────────────────────────────────
#
# 同一父 Run 的子树之间互斥：同时可以有若干读分支或一个写分支。占用登记放
# 本代的 meta 目录，同一 Root 的同代 Job 共用。running、blocked、interrupted 持有，其余释放。
# 并行开发用各自的 worktree，每个是一个 Root；程序不创建 worktree。
#
# 一个 Root 最多一个 active 的写 Job。名额与 Job 的 active / paused / stopped 状态以本代 manifest 为准，
# 在代锁内检查和更新，Main Run 的进程退出不会释放名额。--bare 与只读 Job 可并存。只读 Job 在整个寿命内与
# active 写 Job 有过重叠时，持久记录重叠，show 会一直标出，即使写 Job 随后暂停或停止。
# 带委派权的 Run 在其子 Run 持有占用登记期间只写自己的 Run 目录，靠向下运行协议约束。
# pause 检查占用登记与工作区是否干净，并保存各仓 HEAD。unpause 检查名额、列出暂停期间 HEAD 变化。
# 暂停期间 spawn、send 和需要占用登记的恢复被拒绝。Main Run 和已回报且释放占用的 Run 可以保持状态接回。
# resume 只接回对话，暂停状态保留。用户从其它 pane 暂停或取消暂停时，程序把提示发给仍在运行的 Main Run。
#
# 范围写在票据里，实际改动以程序的记录为准：写的 Run 启动和回报时，程序记录 Root 下各仓的 HEAD
# （Root 所在仓加登记过的 submodule）并对比，得出改了哪些仓、有无未提交改动；Delegated Run 的回报只是
# 补充。没有登记为 submodule 的手工 clone，程序发现不了。
#
# 委派写之前检查工作区：Root 下任一仓有已跟踪文件的未提交修改或暂存内容就拒绝；submodule 指针变化不算；
# 未跟踪文件只列出。委派读不拒绝，只记录，该次审阅标为「针对未提交状态」。
# 审阅过期：审阅开始之后该 Root 又有写的 Run 运行过（不分 Job），即标为过期；同时记各仓的 SHA，
# 某个仓的 HEAD 与审阅开始时不同也标为过期——Main Run 自己的提交不经过占用登记，只能从这里看出来。
# 过期在 show 时算出，不写回记录。
#
# Delegated Run 在当前分支直接提交。推送、建 MR、提交根仓的子仓指针遵循项目自己的规则，且需要用户明确要求。
#
# ── 状态、回报与轮次 ──────────────────────────────────────────────────────────────────────────
#
#   running ──report──→ done / failed / blocked
#      │ 进程消失而无回报 → exited          进程中断后被接回 → interrupted
#   任一非 running 状态 ──close──→ closed
#
# 进程在不在，看程序启动它时记下的进程（pid 加启动时刻），不看 pane：Rex 重启后 pane 还在，里面可能只是
# shell。running 可以带 attention 标记（停在权限确认框上、因 API 错误停下），它不是状态：标记写在本代 meta 下该 Run 的 attention.json，Run 又动起来或回报之后清掉。
# 完成以 Delegated Run 主动 `infra agent report` 为准；进程退出而没有回报记为 exited。
# 记录是唯一真相，通知只是提示：Main Run 每次启动、恢复、收到通知之后先用 show 核对。
# wait 默认放后台，靠 harness 的后台命令完成通知回收；harness 不支持时前台阻塞。wait 用轮询。
#
# done、failed、blocked、interrupted 接受 send；running、exited、closed 不接受，pane 里的进程已经不在时
# 同样不接受。对 done / failed 的 send 是新的一轮：重新取占用登记、重新做干净检查和 HEAD 记录，轮次加一，
# 必须再次 report。对 blocked / interrupted 的 send 是答复：仍在原来那一轮，占用登记一直持有。
# 运行协议的默认做法：同一票据的返工发回原 Run；新票据开新 Run；原 Run 已退出或上下文不可靠时开新的。
#
# ── 记录 ──────────────────────────────────────────────────────────────────────────────────────
#
# 项目规范放在项目仓内，由 harness 自动加载；个人的开发方法（Role、运行协议）在 Infra，启动时
# 注入，只能对项目规范加严或补充。
#
# 带 Role 的 run 在 git 仓里取 git rev-parse --show-toplevel 为 Root，保留启动目录作为 Main Run 的 Workdir 和激活目录；只读 Role 启动和接回时使用自己的 Run 目录。submodule 取自己的检出顶层；git 公共目录和 bare 仓顶层拒绝启动，并列出 worktree。
# 在仓外，启动目录本身就是 Root。run 登记 Root、建立本代 meta 和 Job 材料目录（含 runs/r1/），并写入
# .git/info/exclude。--bare 只登记本机 Job，在别的 Root 内启动时给出提示。
#
# 嵌套：Root 之间按目录禁止嵌套——harness 的沙箱按目录放开，外层的写 Job 物理上写得到内层的
# 文件，git 上两者是否相关不改变这一点。向上找祖先目录里的 .infra-agent/；向下查状态目录里的 Root 登记处
# （见「换代」的「状态目录」），不枚举 git。在登记处的锁内，候选路径和已建立、建立中的每条登记都做双向的
# 祖先检查（只查目录会漏掉「父已登记、标记还没建」的空窗），再写一条带主机、进程号和进程启动时刻的
# 「建立中」登记，放锁之后建 .infra-agent/，最后改成已建立；父仓和子仓同时第一次启动也只有一个成功。
# 过期只由登记的归属主机判定：「建立中」的看那台主机上的进程（进程号加启动时刻，防进程号复用）还在不在，
# 不在就按目录有没有建成来补全或删掉；已建立的看 .infra-agent/ 还在不在。别的主机不清——几台主机可以各有
# 一份同名的私有目录（如各自的 /home/aor/Infra）而共用状态目录，看见同名路径证明不了看见的是同一个
# 文件系统。归属主机长期离线时它的登记清不掉，只能手动删。
# 第一次使用登记处时，在它的锁内从旧的 Job 登记补录仍有 .infra-agent/ 的 Root：第 5 片没有单独的
# Root 表，反向检查用的是 Job 登记里的 root 字段。几台主机共用一个 Root 却没有共用状态目录时，跨主机的反向
# 嵌套查不出来。
#
# meta 与任务材料：Root 下的记录按「程序会不会读回来做判断」分成两类。
#   meta      支撑框架流程的数据：Job 摘要与状态、Run 状态、占用登记、锁、委派关系、journal、manifest、审阅的
#             重叠标记、HEAD 快照、会话编号、attention、结构化回报。只在同一个协议编号内有效，格式随协议
#             演进，不做跨协议的兼容。
#   任务材料  和框架无关、和任务相关的记录：spec、issues、map、证据、各 Run 的笔记与进度、回报正文。程序只写
#             或原样展示，从不解析；换代时原样保留，给接续的 Job 和人阅读。程序一旦要从某样东西里得出
#             「已回报、可释放、可再发一轮」之类的结论，它就是 meta。
#   <Root>/.infra-agent/lock          跨协议不变的锁：只保护 current 的读改写和第一代的建立
#   <Root>/.infra-agent/current       协议编号、代号、这一代由哪台主机何时建立；整份原子替换
#   <Root>/.infra-agent/meta/<代号>/   这一代的控制状态，含这一代自己的锁（下文的「Root 的锁」）
#   <Root>/.infra-agent/jobs/<job>/   任务材料；runs/<run>/ 是该 Run 的可写目录（只读 Run 的启动目录，r1 是
#                                     Main Run 的），另放一个本代专用的结构化回报文件
# Root 之内跨协议要保持不变的只有三样：lock 的位置、current 的格式、任务材料的目录位置。Root 之外，状态目录
# 外层的 Root 登记处、Job 占号和它们的锁也要跨协议稳定，见「状态目录」。第 5b 片之前的文件
# （.lock、task.json、occupancy/、<job>/）不在这些名字里，原地不动，见「第一次部署」。
#
# 换代：current 指定这个 Root 当前使用的代。协议不兼容时重置整代，旧 meta 和任务材料留在各自的目录。
#   协议编号  agentctl 里手写的一个整数。改了 meta 的布局、结构化回报的格式、状态机，或程序与 Role 双方都依赖
#             的约定时加一；无关的 switch（Role 的提示词、harness 表、账号）不变。单测里固定一份 meta 和回报
#             的样例，格式变了而编号没变就失败；状态机另配一个行为样例（blocked → send → done）。样例拦不住
#             「改了样例却忘了加号」和程序与 Role 共同约定的变化，这两样靠评审。构建的哈希另记进 Job 记录，
#             只供排查。
#             同一编号下新程序直接接着用这一代：启动和 resume 一律用当前 generation 重新渲染 Role，已经在
#             运行的 Run 继续用启动时的版本。现有的按 Job 持有 catalog 的 GC root 照旧：活着的 Claude 还会
#             调用启动时 settings 里引用的 hook。
#   不兼容    current 的协议编号和程序的不同时，对这个 Root 会写 meta 的动作一律拒绝并提示重置；harness 的
#             hook 静默不写；show 只给出 current 的内容和任务材料的路径。switch 和重置是两个时刻：switch 之后
#             新程序拒绝操作不兼容的这一代，仍认得它的旧程序（别的主机上的、已经在跑的）照常工作，直到
#             current 被替换。
#   失效      Job 所属的代号已经不是 current 的（被重置过，协议可能相同）：显式 show 只给「它属于已失效的
#             那一代」、旧材料的路径，以及标明是当前这一代的建立主机和时刻——连续重置过几次时，current 只
#             记得最后一次，不能当成这个 Job 失效的原因；归属主机上可以 stop，只清本机登记和 GC root，不碰 Root；不带编号的
#             resume 不选它；其余动作拒绝。清理时要挡住已经读了旧登记的会话 hook 把登记写回来。--bare 在
#             Root 上本来就没有 meta，它的本机登记另带标记，不会因为「没有代号」被当成第 5 片的遗留登记。
#   代号      每建一代取一个不复用的代号：同一协议重置两次、回滚到旧构建都不会复用。进程启动时拿到所属的
#             代号（记进本机登记和受管环境的变量，Rex 的恢复命令能还原出它，cc-claude 的启动器一并透传），
#             meta 的路径一律按这个代号拼，不按 current 现读——否则旧的 wait 到下一轮就会写进新一代。每次进
#             这一代的锁都核对 current 仍是这一代，不是就停下并说明。更新只写已经存在的代目录，不顺手建出
#             父目录：被换掉的一代不会被晚到的写入重建。重置不拿旧代的锁。
#   重置      `infra agent reset`，只限用户，受管 Run 内调用被拒绝；协议编号相同时也能用。
#             预览只给跨协议读得出来的东西：Root、当前代号与协议编号、这一代由哪台主机何时建立、任务材料
#             的目录，以及「这一代的所有 Job 都将失效，包括其它主机上的；仍在运行的进程不会因此停下」。不逐个
#             列 Job：新程序读不懂旧代的 meta，粒度本来也是整代。确认后在 lock 内复核代号未变（确认期间
#             别人已经换过代，这次确认作废），完整建好新一代再原子替换 current：替换之前退出，旧代照常可用；
#             替换之后退出，新代已经可用。旧代目录原样保留，不删、不改名。保证的是新一代不被旧代的晚到动作
#             写到。旧代目录在重置之后仍可能变化，运行中的 harness 进程也可能继续改工作区。归属主机
#             离线或重装时也能重置。
#   接续      重置之后新开 Job，不沿用原编号：会话、委派关系、轮次和护栏计数本来都重新开始，旧代的晚到动作
#             （叶子晚写的回报、Rex 晚到的 resume、容器退出时的清理）也碰不到新执行的对象。
#             run --continue-from <旧 Job> 把旧材料的位置和阅读顺序写入 Main Run 的初始输入，新产出写入
#             新 Job 的目录。旧目录在旧进程退出之前仍可能变化，要固定内容就先复制一份。换代之后对话续不上，
#             所以运行协议要求进度落在任务材料里，不能只留在对话里。
#   结构化回报 report 先写回报正文，再原子地发布一个本代专用的回报文件：代号、Job、Run、轮次、唯一的回报编号、
#             verdict、证据的引用；写 Run 的 HEAD 和未提交修改在这一刻采集，一并写进去（推迟到对账时采，
#             会把期间别人的改动算进来）。它放在 Run 的可写目录（只读 Run 的沙箱只放开这一处），逻辑上是
#             meta：控制端只消费本代、当轮、没有消费过的回报，上一代留下的一律忽略。wait 先认已发布的回报，
#             再把进程消失的判为 exited；show 只读地把已发布、尚未对账的回报合并显示。带委派权的 Run 的
#             回报检查见第 7 片「回报」。
#             每次进入可回报的 running 只接受一次发布：对账之前的第二次 report 也被拒绝；blocked 收到 send 的
#             答复之后，即使仍在同一轮，也重新开放一次。wait、show、send、close、占用的判定和 resume 都用这
#             一套裁决。
#   第一次部署 第 5 片的程序不认识 current，照旧在 Root 顶层写旧文件，新的锁约束不了它。做法是先收尾、再一起
#             switch：旧程序还在时把要正常结束的 Job stop 掉；共用这个 Root 的主机全部 switch 之后再用新版本，
#             否则旧程序之后仍能开 Job。switch 只换掉之后调用的程序，已经启动的旧进程不会因此停下。
#             建第一代时，Root 顶层还有旧的 task.json、或 occupancy/ 里有登记，就拒绝并列出这些登记写着的
#             Job 编号和主机；只读这两样判断有没有，不清理也不改写。已经 switch 了才发现的：新程序的 stop
#             只清本机登记、不碰 Root，解不开这项拒绝，提示里写明；由用户核实旧进程都已不在之后带 --force，
#             它只越过这一项检查。这项检查发现不了从没委派过的旧 Main Run，也发现不了已经没有占用、进程却
#             还活着的 Job。
#             旧的 <job>/ 目录整份留给人看，新版本不从中恢复执行状态。本机状态目录里旧格式（没有代号）的
#             登记只允许 stop：只清本机登记和 GC root，不碰 Root。
#   状态目录  ~/.infra/agent 可以被几台主机、宿主机与容器共用（软链到共享盘），程序不假设它是本机私有的。
#             分两层，什么归本机由程序决定，用户整个软链 ~/.infra 即可：
#               host/<主机名>/  只对这台主机有意义的：进程登记（进程号、pane、Rex 的对象）、GC root、具名账号
#                               的默认 HOME（集群实体可指定共享账号目录，Codex 的 SQLite 数据库在各节点本地）、harness hook
#                               的固定入口（指向本机 store 的链接，如 ../harness/codex/codex.nix 的
#                               codex-run-hook）。容器的主机名带后缀，自然是另一个目录
#               外层            可以共用的：Root 登记处和它的锁、Job 占号、Job 在哪个 Root 和哪一代的定位记录。
#                               不同协议的程序会同时用它做嵌套检查和占号，所以要跨协议稳定
#             存活只核对本机目录里的进程，先判归属主机再探测。list 列出各 Job 的归属；
#             别的主机上的 show 不写任何东西，wait 被拒绝，resume 不探测本机同号的进程
#             和 pane。容器里能回报，但不对账宿主机的进程：Job 归哪台宿主机，和眼下能不能核实它的进程是两回事。
#             激活时 agentStateMove 按登记的主机搬迁旧 Job，先重新固定 GC root，再移走旧链接。具名账号搬入
#             本机账号目录或实体指定的 sharedAccounts；目标已存在时保留原目录，跨文件系统复制成功才发布。
#             codexRunHook 在本机 host/<主机名>/ 下建立固定入口，首次建立时提示到各账号的 /hooks 审核。
#             程序不为集群另做设计：要几台主机协同，就把代码仓和 ~/.infra 放到共享盘、软链回各自的 HOME。
#             本 aspect 的 settings 声明 sharedPaths（共享盘的路径列表，默认为空），集群机器在实体声明里填上；
#             run 时 Root 在这些路径之下、状态目录的真实路径却不在，就提示把 ~/.infra 放到共享盘，只提示，
#             不拦启动。路径都先取真实路径、按目录边界比较；它只能指出明显的配置差异，证明不了两台主机真的
#             共用同一个挂载。
#   Job 编号  j 加 24 位随机十六进制数。在状态目录外层独占创建占号文件，永不删除，再避开 Root 下
#             已有的材料目录。Rex 的恢复命令和受管环境里的编号因此不会指向别的执行：找不到的目标直接失效，
#             不退回按当前目录或 current 去找。恢复命令仍只带一个目标参数，Rex 的信任规则不用改。
#
# Job 归属于启动它的主机。list 标出归属；show 只读查看；wait、resume、pause、unpause、spawn、send、stop、close、attach
# 在别的主机上拒绝。归属校验先于 pid 和 pane 的存活探测。
#
# Job 存活期间为它用到的 store 产物持有 GC root，stop 时删除：root 的是 harness 表，Role 的设置、提示词、
# 插件和 hook 程序都在它的闭包里；每次启动或接回 Run 时把当时的那张表加进去。启动和 resume 一律用当前
# generation 重新渲染 Role（harness 表不随环境传给 Run）；Job 登记里的旧路径只供排查。已经在
# 运行的 Run 继续用启动时的版本。
# 凭据只保存引用，不写进 store、记录或日志。
#
# ── harness 与账号 ────────────────────────────────────────────────────────────────────────────
#
# 一个 Job 里的 Run 可以跑在不同的 harness 和账号上，各自记在 Run 的记录里，接回时照记录来。
# 账号的定义和三种形态见 ../account/account.nix，程序怎样用账号条目见 agentctl/accounts.py。
#   - 不给账号：用 harness 日常的登录。Delegated Run 默认和 Main Run 用同一个 harness，但不继承它的账号——
#     用哪个订阅每次都要说出来。
#   - 账号属于某个 harness，给了 --account 也就定了 harness；和 --harness 矛盾时拒绝。
#   - 账号在本机不可用（凭据文件不在、还没登录、部署目录不在）时，run 和 spawn 拒绝并说明怎么办，
#     不退回默认登录。
#   - 账号可以声明只用于 Delegated Run、只跑某种权限的 Role；带启动器的账号不激活开发环境。
#   - 会话编号：harness 能在启动时指定的由程序预定；不能的（Codex）由它的 hook 回报，回报之前中断的
#     Delegated Run 接回时带着初始输入重新开始，Main Run 则无法接回。
#
# ── 权限 ──────────────────────────────────────────────────────────────────────────────────────
#
# Role 的 `approval` 取 auto（默认，沿用用户日常的自动审查）或 ask。框架不提供全部放行，容器账号也不例外。
# 权限确认只能由用户回答：Main Run 不得代答，也不得用 send 往确认框发按键。
# 被自动审查拒绝而无法继续时，按 blocked 回报并写明被拒绝的操作，不得换写法绕过（写进运行协议）。
# Run 停在确认框上时，wait 以 attention 返回并指出 pane（同一次只提示一次，再 wait 就接着等结果），show
# 一直显示到它又动起来；检测靠 Role 叠加的 hook 调用 aor.agent.attention（约定见 ../harness/harness.nix），
# hook 不可用则退回靠 wait 超时。因 API 错误停下（额度耗尽等）同理。
#
# 「只读」的定义：除了本 Run 的目录 <Root>/.infra-agent/jobs/<job>/runs/<run>/ 之外，不修改 Root 下的任何
# 内容。Run 目录是这个 Run 的可写目录：过程笔记、证据、进度都写在这里，Main Run 经 wait / show 读取。
# report 在该目录发布结构化回报，正文用于保留证据；控制端按代和轮次对账。
#
# 只读用系统级限制实现，不靠模型自觉。规则与 harness 无关，各 harness 在自己的 .nix 里给出做法和实测：
#   - 只读的 Run 以它的 Run 目录为启动目录，harness 的沙箱只放开这一个目录。子 Run 的 Workdir 在初始输入里，Main Run 用 show r1 查看。
#   - harness 自带的写文件工具一并去掉或限制到 Run 目录（沙箱通常只管 shell 及其子进程）。
#   - 程序不依赖任何 harness 自己的临时目录或状态目录：Run 需要落盘的东西都写在 Run 目录。
#     harness 的沙箱若额外放开了别的目录（如它自己的临时目录），Root 不能建在那里面。
#   Claude  见 ../harness/claude/claude.nix。
#   Codex   见 ../harness/codex/codex.nix。它的 Main Run 也在沙箱里（用户日常的那个），`infra agent` 的委派
#           动作靠放行规则在沙箱之外运行。
# report 的正文从标准输入读取，由程序写成证据文件。
# 只读 Run 在沙箱内发布；wait、spawn 等控制动作在沙箱之外更新本代 meta 和占用登记。
# show 纯查看。当前占用、审阅是否过期、尚未落盘的退出和回报均现场计算；别的主机或容器不探测本机进程。
# resume 和其它控制动作自己落盘对账。
#
# 代价：只读的 Run 跑不了会往项目目录写产物的测试。这类测试交给 implementer 跑，结果写进它的回报，
# reviewer 读回报里的证据；不为只读的 Run 放开构建目录——放开之后「只读」就不再能一句话说清。
#
# ── Rex 布局与恢复 ────────────────────────────────────────────────────────────────────────────
#
# Main Run 在用户敲命令的当前 pane 里运行，不新建 session、不改名。spawn 默认在同一 session 新开标签页
# （名字「Role·票据或简短说明」，不抢焦点，进程退出后保留）；Run 记录保存 block 编号。不在 Rex 里时 run 可用，
# spawn 失败并说明。用户手动关掉标签页 → exited。关掉 Main Run 的 pane 不影响 Delegated Run。
# Rex 承载受管 Run 的交互 pane。临时参与实验、只在共享盘交换数据与结果的节点无需常驻 Rex。
#
# 恢复统一由 `infra agent resume <编号>` 负责（Job 编号接回 Main Run，`<job>/<run>` 接回 Delegated Run）。
# spawn 开出的标签页里跑的就是这条命令：第一次进入是启动，之后再进入是接回，启动命令都在那一刻拼出来。
# 程序向 Rex 上报这条命令，身份全在参数里（Rex 恢复时不带原来的环境变量）；Rex 怎样才肯执行它、harness
# 自己的恢复上报为什么不会让同一个 Run 启动两份，见 agentctl/restore.py。启动时预定会话编号并记进记录
# （`claude --session-id <uuid>`），恢复用 `--resume <uuid>`。
# 接回后：Main Run 先 show 对账。Delegated Run 回报过的状态不变；没回报的记为 interrupted 并保留占用
# 登记，由 Main Run 决定 send 让它继续还是 close。Rex 没能接回的，对账时记为 exited；之后才被接回（或
# 用户手动 resume）时改记 interrupted，占用登记重新取，取不到就拒绝。
# 在 Root 下不带编号执行 resume，接回该 Root 下没有存活 Main Run 的 Job。
# Rex 恢复程序要三个条件，缺一个 pane 里就只剩 shell：下面的信任规则（写进 Rex 的 init.lua，改动后要
# `rex config reload` 或重启 server）；`infra` 在登录 shell 的 PATH 上；登录 shell 的启动文件不把自己换成
# 别的 shell，也不在第一个提示符处启动别的前台程序（见 trait/dev/shell/shell.nix 的 execFish、
# trait/env/runtime/devenv.nix 的 bash hook）。Rex 对同一条保存的记录只试一次。
#
# ── 实现形态 ──────────────────────────────────────────────────────────────────────────────────
#
# agentctl/ 是标准库 Python 的多模块包（记录、占用登记、状态转移、Rex 调用、启动），不放 PATH，经 store
# 路径由 `infra` 调用；本 aspect 经 aor.control.automation 公开程序路径。
# 程序不认识任何 harness，也不认识 devenv：按「harness + Role + 账号」查 catalog.json 拼命令，激活开发
# 环境的程序由 `infra` 放在动作名之前传入（--env-activate，约定见 agentctl/launch.py 的 activation）。
# Run 启动时激活 Workdir 上已有的 Project 绑定，不重新绑定：没有绑定就直接启动并在记录里注明；有绑定而
# 激活失败则拒绝启动。Main Run 由用户的 shell 启动，shell 里已经激活时直接沿用。
# 激活程序由 Env 提供（trait/env/runtime/devenv.nix 的 env-activate），trait/cli/agent 把它传进来。
# 第一次激活要构建环境，可能几分钟，期间 run / spawn 没有输出。
# 状态是普通 JSON 文件加只追加的 journal.jsonl，写入用临时文件加改名；不用 SQLite，不设常驻进程，每个动作
# 是一个短命进程。占用登记是文件内容，flock 只用于修改文件的瞬间。与 Rex 的交互全部经 `rex` 命令行。
#
# ── 各动作的规则（入口与调用者分组见 trait/cli/agent/agent.nix）────────────────────────────────
#
# resume    只能由用户（或 Rex）执行；进程还活着时拒绝，不启动第二份。接回 Delegated Run 要在 Rex 的 pane 里。
# attach    把焦点切到 Run 的 pane：Job 编号是 Main Run，`<run>` 是 Delegated Run。
# run       默认以 orchestrator 启动；--role 指定其它 Role；--bare 不带 Role、不注入任何自动化指令；
#           --harness、--account 见「harness 与账号」。
# spawn     --harness、--account 同上。Rex 没能开出标签页时，这个 Run 记为 exited 并释放占用登记。
# accounts  列出 harness 和具名账号，以及各账号在本机是否可用。谁都可以调用。
# login     只能由用户执行：在账号目录里运行 harness 的登录命令，只对「登录」形态的账号有意义。
# stop      有 running / blocked / interrupted 的 Delegated Run 时默认拒绝并列出，--force 才终止（记为
#           exited）；然后关子 Run 的 pane、释放占用登记和写 Job 名额。Main Run 的对话和记录保留。
# pause / unpause  用户或同 Job 的 Main Run 变更 Job 状态，见「互斥与工作区」。
# unlock    用户可在任意主机预览并确认清除当前代的占用登记；Job 本身的状态保留。
# reset     用户确认后替换整代 current；旧材料可由 run --continue-from <旧 Job> 接续，见「换代」。
# report    Run 不处于 running 时拒绝。写的 Run 回报时程序记录各仓 HEAD 的变化和未提交的修改。
# send      正文经 Rex 作为一次输入提交给对方的 pane。Main Run 和用户都可以调用。
# close     对 running 的 Run 需要 --force。
#
# ── 否掉的做法 ────────────────────────────────────────────────────────────────────────────────
#
# 标着「初稿」「首版」「修订」的是这套设计自己走过又放弃的做法。每个 Role 一个独立配置目录见 ../role/role.nix。
#
#   - 在 Claude agent teams 或 `claude --bg` 之上构建：不用自己管进程和回收。但它们只属于一种 harness，
#     执行过程对用户不可见，也没有独立于对话的记录。
#   - 与开发环境并列的 Agent 环境（初稿的 AgentEnv，放 `env/agent/`）：概念上对称。但它没有自己的内容：
#     harness 配置归 harness，Role 归 `ai/role`，剩下的只是一次启动时的参数拼接。
#   - 启动时选定模式（初稿的 `run <chat|workflow|daemon>`）：模式要求启动前就决定这段对话是什么，实际是聊到
#     一半才明确要做任务。现在（修订）聊到一半要走流程时，由 Main Run 委派一个流程 Role；一开始就确定的，
#     直接用 `infra agent run --role <流程 Role>` 启动。
#   - 流程写成由用户触发的 skill（首版的 Playbook，`/infra:<名字>`）：在当前对话里原地开始，上下文不丢、
#     不换 pane，正文触发后才进上下文。但它让流程有了 Role 之外的第二个载体，还带着一整套配套：两个 harness
#     各自的插件、按次打开的启动参数、Task 登记。修订后流程只是一个有委派权、说明里写了步骤的 Role，
#     Playbook、插件和 Task 一并去掉。
#   - 委派只有一层（首版）：Delegated Run 不能再委派，互斥、计数和通知都不必考虑树。但流程 Role 被委派之后
#     自己还要委派实现和审阅，一层不够；这条限制本来就是为了先绕开互斥在树里怎么算。修订后放开深度，互斥只在
#     同一个委派者的子 Run 之间。
#   - 命令行按次调整委派权（`run --delegates`，以及让 `--bare` 按次打开委派）：不改 Role 就能收窄或放开。
#     但委派权一旦可以脱离 Role，运行协议就得按 Job 注入，harness 表里每个 Role 要多一份变体。想自由调度时用
#     orchestrator，要别的组合就定义一个 Role；`--bare` 永远没有委派权。
#   - Role 之间的继承（`extends`）：协议不必每个 Role 抄一遍。但协议拆成两半之后——向下的一半按委派权自动
#     接上，向上的一半由 `spawn` 写进初始输入——要靠继承消除的重复已经没有了；其它共享的文字用 Nix 的值。
#     等出现 Nix 的写法表达不了的共享再考虑。
#   - 写权随委派转移：父 Run 把占用登记借给写的子 Run，记录能说出此刻谁在写。但要多出借出、收回两种状态
#     转移，而登记本来就拦不住进程写文件。
#   - 同一个 Root 下的 Job 之间不互斥，`run` 只提示（修订的初稿）：Main Run 是用户自己启动的，不拦。但 Task
#     锁去掉之后，两个 Job 各委派一个写的 Run 就能同时写，回报里的 HEAD 对比混进对方的提交，而这是程序唯一能
#     替模型作证的东西。现在一个 Root 最多一个执行中的非只读 Job。
#   - Job 之间仍不互斥，只让各 Job 的第一层委派在 Root 范围互斥：不拦 `run`。但互斥规则要按层分两种，
#     Main Run 自己的提交仍然归不到 Job 头上。
#   - 按进程是否活着判断 Job 在不在执行：不需要 `pause`，退出对话就是暂停。但别的主机上的进程判断不了，
#     用户也希望暂停时对话留在 pane 里。现在是显式的 `pause` / `unpause`；代价是暂停期间 Main Run 不写文件只靠
#     协议。
#   - 只读 Role 的 Job 也占名额：规则只有一句。但只读的 Job 动不了工作区，没有理由拦它。
#   - `pause` 不要求工作区干净，只记录并告知接手的一方：暂停没有额外步骤。但带着未提交的修改换手，
#     「这段时间的 HEAD 变化属于这个 Job」在暂停那一刻就不成立了。现在和委派写之前用同一条检查。
#   - 暂停期间把需要占用的子 Run 接回来、只是不给占用登记：可以切过去看它做到哪了。但会多出一种进程
#     活着、没有占用、这一轮也没结束的状态。现在拒绝接回，它的笔记和记录在 Run 目录里。
#   - 所有写的 Role 回报时都拿 Root 的锁：按读写权限划线，规则是一句话。但锁是给有孩子的 Run 用的，
#     没有委派权的写 Role 不需要，在 Codex 的沙箱里还可能拿不到。现在按委派权划线。
#   - `run` 不往 Root 写，Main Run 没有自己的 Run 目录（首版）：随手开的对话不在项目里留痕迹。但只读的
#     Role 直接启动时 Root 成了沙箱放开的启动目录，直接启动的流程 Role 在第一次委派之前没有地方落盘。现在带
#     Role 的 `run` 启动时就建 `runs/r1/`，Main Run 和子 Run 同构。
#   - `show` 先对账再显示（首版）：看到的总是落过盘的状态。但对账要锁 Root、改共享文件，只读的 Run 和别的
#     主机做不了。现在 `show` 只读记录，结论现场算出，落盘留给归属主机上的控制动作。
#   - 恢复时一律按当前 generation 重新渲染，升级前要求结束 Job（首版）：不必保存旧版本。但升级那一刻
#     进行中的任务要么接不回来，要么落在半旧半新的状态，离线主机上的 Job 也结束不了。现在同一协议编号下照旧
#     重新渲染；协议不兼容时不要求先结束，由用户换代：丢弃整代 meta，保留任务材料。
#   - Job 按启动时的版本做完（版本固定，修订的前三版）：switch 不打断进行中的 Job。但新程序要能把命令转交给
#     旧程序，于是要有不随版本变化的入口、按 Job 的 GC root、跨版本的准入锁和摘要；归属主机离线时，还得由
#     不认识旧格式的程序废弃旧占用。第四轮审阅指出废弃的事务、两把锁的次序和旧进程的在途写回都没有闭合，
#     每补一处都在冻结更多跨版本的格式。现在 meta 不跨协议，Root 之内跨协议不变的只有锁、current 和任务材料
#     的位置；Root 之外是状态目录里的 Root 登记处和 Job 占号。
#   - 重置时逐个列出将失效的 Job：预览更具体。但新程序读不懂旧代的 meta，要列就得再冻结一份跨协议的
#     Job 清单；粒度本来就是整代，列出来也不改变用户能做的选择。现在只给整代的信息和任务材料的目录。
#   - 换代之后沿用原 Job 编号：用户看到的还是同一件事。但旧代的晚到动作（叶子的回报、Rex 的恢复、容器的
#     清理）会命中新执行的对象，而会话、委派关系和计数本来都已重新开始。现在新开 Job，引用旧材料的路径。
#   - 版本标识取构建哈希或 catalog 的 store 路径：不会漏掉不兼容的改动。但改一句提示词也会要求重置；
#     catalog 里有账号和启动器，不同主机本来就不同。现在用手写的协议编号，改格式而没改编号由样例测试拦下。
#   - 嵌套按 git 关系判定，只拒绝 submodule：路径上嵌套而 git 上独立的 worktree 各自能用（如建在主工作区里的
#     `.claude/worktrees/`）。但 harness 的沙箱按目录放开，外层的写 Job 物理上写得到内层。现在按目录禁止。
#   - 为共享盘专门设计跨主机的登记处（按路径前缀选登记位置）：程序自己保证跨主机的嵌套检查。但这是只为
#     集群存在的机制。现在程序只保证状态目录可以被共享，要协同就把代码仓和 `~/.infra` 放到共享盘再软链回来；
#     settings 里声明的共享盘路径只用来提示。
#   - 状态目录拆成共享和本机两个根，由用户分别安放：更灵活。但用户要软链的是其中一个子目录，多一个要记的
#     约定。现在程序在状态目录里按主机分出 `host/<主机名>/`，默认账号目录、hook 入口、GC root、进程登记都在里面，
#     整个 `~/.infra` 软链到共享盘即可。集群可另外指定共享的具名账号目录，让节点沿用同一次登录。Codex 的 SQLite WAL 要求读写进程在同一台主机，经 `CODEX_SQLITE_HOME` 留在节点本地。
#   - 别的主机用 `unlock` 只放掉离线 Job 的名额（同一协议内的部分释放）：只动一个 Job。但要给它一个新的
#     终态，并处理原主机回来后的动作和进程，等于在同一协议里又做一遍废弃。现在 `unlock` 只清占用登记，
#     放掉名额统一用整代重置。
#   - 深度护栏也能经用户同意越过：和数量护栏一致。但委派关系在求值期就确定，正常的链到不了上限，碰到它
#     只说明成环后在绕圈。现在它是硬上限，要更深就改设置值。
#   - `spawn --split` 在调用者旁边分屏：少切标签页。但回收是按标签页关的，父子共用一个标签页就要改成按
#     pane 开和关，和委派树的正确性无关。推迟。
#   - 深层 Run 的权限确认逐层上报：沿用现有的回报路径。但每一层都要醒来转述，`blocked` 还会结束中间层的
#     这一轮。现在由程序读记录，直达 Main Run。
#   - 按 git 仓互斥、由程序为每个写任务分配 worktree（初稿）：并行度更高。但 submodule monorepo 的子仓是联合
#     开发的，一个子仓的改动会影响其它子仓的测试；submodule 的多 checkout 本身也有限制。现在互斥的单位是启动
#     目录（Root），并行开发沿用用户自己的 worktree。
#   - Root 一律取启动时的当前目录（修订前）：定义最简单。但同一份检出的两个子目录会成为两个互不嵌套的
#     Root，各有名额和锁，改的是同一棵工作树。现在带 Role 的 `run` 在 git 仓里取工作区顶层作 Root，启动目录
#     留作 Workdir；要求用户先换到顶层再启动的做法没有采纳，多一步而没有换来什么。
#   - worktree 与 Job 分开登记，互斥的单位从 Root 改成工作区（`.infra-agent/worktree/<名字>` 与
#     `.infra-agent/job/<job>` 相互绑定）：一般的仓不换布局就能并行，两个 Job 也能先后用同一个 worktree。但名额、
#     版本、占用登记、干净检查和 HEAD 对比都建立在「一个 Root 就是一个工作区」之上，要逐条改挂到工作区；bare
#     布局的 worktree 又不在 `.infra-agent/` 下，两种仓仍然是两套。现在需要并行的开发仓统一用 bare 布局，
#     worktree 就是 Root。
#   - 记录放执行主机本地的状态目录（初稿）：不污染项目目录。但记录应该跟着工作区走，共享文件系统上的其它
#     机器要能查看。现在放 `<Root>/.infra-agent/`，经 `.git/info/exclude` 忽略。
#   - 程序内置各 harness 的启动方式：实现直接。但 harness 的差异会漏进程序。现在各 harness 在构建时把 Role
#     渲染成启动说明、汇总成一张表，程序只查表，测试可以用假的 harness 条目。
#
# ── 代价 ──────────────────────────────────────────────────────────────────────────────────────
#
# 上面各节的规则带来的后果，集中列一遍。叠加不等于隔离见 ../role/role.nix。
#
#   - 委派是一棵树，指令只在父子之间传（修订）。 有委派权的 Role 在任何一层都可以再委派；`send`、`close`、
#     `wait` 只对自己直接委派出来的 Run，查看不限。深度和数量靠护栏，数量按整个 Job 算，深度不能越过。
#     只有 running 的父 Run 能委派或发指令：回报过的中间层不能再长出子树，用户直接对深层 Run `send` 也受此限。
#   - 同一个委派者的子 Run 之间不能并行写（修订）。 要么若干读的，要么只有一个写的；委派者在子 Run 工作
#     期间自己不写，每一层都只靠运行协议。一个 Run 的回报对它整棵子树负责；一支是否占用也看整棵子树，父 Run
#     退出后它的孩子仍然挡住冲突的兄弟。
#   - 只读的 Role 不能有委派权（修订）。 沙箱里做不了委派；只读的工作要拆分时用 harness 内置的子 agent。
#     以后的流程 Role 若要并行委派只读的审阅，它自己就必须有写权限。
#   - 一个 Root 最多一个执行中的非只读 Job（修订）。 被打断时 `pause` 当前的 Job、另起一个，回来再
#     `unpause`；`pause` 之前要先提交或 stash。忘了 `pause` 或 `stop` 的 Job 会挡住下一次 `run`，归属主机离线
#     时只能整代重置。并行开发仍然用各自的 worktree。
#   - 名额保证的范围有限（修订）。 它约束受管的控制动作，不约束进程：暂停的 Main Run 不改文件只靠协议，
#     `--bare` 有写权限却不占名额。只读的 Job 可以和写的 Job 并存，它的审阅针对的是一个正在变化的工作区。
#   - 每次带 Role 的 `run` 都在 Root 下留一个记录目录（修订）。 处在别的 Root 之内时这样的 `run` 被拒绝。
#   - Role 能委派不等于这次启动的环境能委派（修订）。 账号和 harness 各自声明它的 Delegated Run 能不能
#     委派，没有验证过的组合启动不了。
#   - 在当前对话里原地开始流程的入口没有了（修订）。 走流程要么一开始就用流程 Role 启动，要么由 Main Run
#     委派出去，上下文靠票据传递。
#   - 中间层没了，它的子树只能清理（修订）。 孤儿不由上一层接管，已经提交的成果留在仓里。
#   - 互斥和委派限制是防误操作，不是安全边界。 占用登记是文件内容，不阻止任何进程读写文件；Main Run 自己的
#     写入只受运行协议约束。
#   - 只读的 Run 用沙箱强制，可写的只有它自己的 Run 目录。 它因此跑不了会往项目目录写产物的测试；
#     `report` 也只能写 Run 目录，占用登记的释放和日志由沙箱之外的控制动作（`wait`、`spawn` 等）对账完成；
#     修订后 `show` 不再对账，日志里的事件会比实际晚到下一个控制动作。
#   - Job 归属于启动它的主机，其它机器只能查看，首版不做跨机接管。
#   - 协议不兼容的升级要换代（修订）。 同一协议编号下 switch 不打断 Job，Role 在下一次启动或接回时更新。
#     协议编号变了，新程序就不再操作这个 Root 上的 Job；仍认得它的旧程序在重置之前照常工作。由用户重置之后
#     这一代才整体失效：整代 meta 丢弃，任务材料保留，之后新开 Job 接续，
#     对话续不上——所以进度必须落在任务材料里。重置不需要旧程序在场，离线主机占住的 Root 也能放开；仍在
#     运行的进程拦不住。第一次切换前，共用一个 Root 的主机要一起 switch。
#   - Root 之间按目录禁止嵌套（修订）。 反方向的检查查本机状态目录里的登记处，跨主机成立要靠共享状态
#     目录。路径上嵌套的 worktree 和外层工作区不能都跑带 Role 的 Job。
#   - 持续职责（初稿的 Daemon）推迟。 它需要可靠的事件唤醒，首版不建设。
#
# ── 暂存：实现分片与验收（各片完成后删掉对应的行）──────────────────────────────────────────────
#
#   0 前置实测   已完成（2026-12-10），结果记在 ../harness/claude/claude.nix 和上面的「权限」一节
#   1 只读贯通   三层验收已通过（2026-12-10）。只支持 Claude 和默认账号；orchestrator、reviewer；/infra:feature；动作 run begin spawn
#                wait report show list close finish stop unlock resume（resume 仅手动接回 Main Run）；
#                Task 锁和读的占用登记；不激活开发环境
#   2 写路径     三层验收已通过（2026-12-10）。implementer、写的占用登记、干净检查、HEAD 对比、
#                审阅过期、send 与轮次、护栏；开发环境激活（程序一侧在这一片，Env 一侧 2026-12-14 接通：
#                第 1 层用假的激活程序；第 2 层用真的 devenv 加临时绑定跑过 Main Run 的有绑定、没有绑定、
#                绑定坏掉、沿用 shell 四种情况；第 3 层 2026-12-14 在绑到 cutlass 的临时仓里用 Claude 跑过：
#                Main Run 和 reviewer 都在环境里启动，`devenv shell` 一路 exec 到 harness，`infra` 和 harness
#                之间没有多出进程，两个 pane 的恢复记录都只有 `infra` 这一条；手动 resume 回到原对话且环境
#                已激活。Rex 重启后的自动接回在有绑定的目录里起初失败——bash 的 devenv hook 抢先进了环境
#                shell，Run 一份都没起来；改成恢复用的 shell 不挂 hook（trait/env/runtime/devenv.nix）之后
#                重跑：Main Run 和一个回报过、没有 close 的 reviewer 各被接回一份，都在环境里。
#                Project 的 task 失败时 `devenv shell` 仍然返回 0，--check 另外看 task 的结果（同日补上，
#                临时绑定加一个必定失败的 task 验过，没有经过真实的 Run）。
#                验收时还发现 Claude 的 Run 接回后停在 manual mode，已在 ../harness/claude/claude.nix 修掉
#                （显式传权限模式）；修后重跑整套场景：reviewer 正在干活时重启 Rex，Main Run 和它各被
#                接回一份，都是 auto mode，接回后 Main Run 写文件、跑命令，reviewer 把审查做完并上报，
#                全程没有弹确认框）
#   3 恢复       三层验收已通过（2026-12-11，第 2、3 层用单独起的 Rex server 真重启过）。Rex 自动恢复、
#                interrupted、attention 的两个 hook、GC root、attach；接回时用第一次启动时的那个可执行文件。
#                StopFailure 这一路只直接调用过 hook 程序，没有等到真的 API 错误
#   4 账号       三层验收已通过（2026-12-11，第 3 层：Claude 的 Main Run 委派 Codex 的 reviewer 和容器里的
#                implementer）。具名账号的三种形态、run / spawn 的 --account 与 --harness、accounts、login；
#                为了用 Codex 的多账号验收，提前接入了 Codex 的启动说明（Role、只读沙箱、会话编号回报、
#                attention）。第 3 层没验到的两项：Codex 的只读沙箱拦下一次真实写入（reviewer 按 Role 说明
#                自己拒绝了，没走到沙箱；同一组参数用 `codex sandbox` 探测过）、Codex 上的确认框标记
#                （没出现过确认框，hook 只用样例输入调用过）。验收后才补的一处也没经过真实的 Run：
#                容器账号的启动器退出时清掉容器里的进程（../account/cc-claude.nix，清理逻辑单独验过）
#   5 Codex      三层验收已通过（第 1、2 层 2026-12-11，第 3 层 2026-12-14：Codex 的 Main Run 委派 Codex 的
#                reviewer）。Playbook 插件按次打开、Main Run 的放行规则、Role 里给 Codex 的补充说明，做法和
#                探测结果见 ../harness/codex/codex.nix；程序一侧没有改动。第 3 层顺带补上了第 4 片的一项：
#                Codex 的只读沙箱拦下了一次真实写入（Read-only file system）。仍然没验到的：Codex 上的确认框
#                标记——reviewer 按 Role 说明拒绝申请提升权限，确认框没有出现
#   5b 换代      已完成。本机通过独立程序包换代、迟到写入、旧版现场回放和协议格式负例。
#                2026-12-16，dgx0014 用 8e1095d 构建 aor@turbo-ai 的 activationPackage 和 agentctl check（187 项）。
#                产物里的 infra agent 配真实 Rex、假 harness，从临时检出子目录启动、委派 reviewer、接收 done 回报并收尾；
#                重置后拒绝接回旧 Job，新 Job 接续旧材料，stop 后仍能 show 旧 Job。
#                场景 11：dgx0014、dgx0020 在 /nfs 的两个 Lustre 客户端上轮流持锁，另一端释放前取锁失败、释放后成功。
#                父、子各先启动一次，在登记后 mkdir 前各暂停一次；同时争锁四次，每次只有一个 Root 建代且只登记一个 Job。
#                第 3 层首批（dgx0020）：Claude 主会话从子目录委派 Codex 0.174.0 implementer。
#                Codex 启动时有效权限不接受 --add-dir，尚未进入对话就退出；wait 看到 exited。
#                该批 Root 在 /tmp，不能据此验证额外可写目录边界。
#                第二批在 dgx0020 的本地 home 下另建临时仓，用同一份 infra。仅给测试用的 Codex 写 Role 显式选
#                workspace-write、排除临时目录和日常额外可写目录，Run 材料目录由原启动参数 --add-dir 放行。
#                从 sub 启动的 r2 在沙箱内回报 blocked；写 result.txt 后 git add 被只读 .git 拒绝，再回报 blocked。
#                收到第二次答复后，r2 经权限审批提交，再在原沙箱回报 done。三份回报都是第 1 轮，快照依次等于
#                初始 HEAD、初始 HEAD、新提交；journal 对账三次，close、finish 成功。
#                场景 12：新建权限为 0700 的 Lustre 账号目录，dgx0020 上为 codex-personal 做一次设备登录。
#                dgx0020（Codex 0.174.0）与 dgx0014（0.177.3）读取同一 auth.json，各经 run --bare --account
#                启动并收到模型回复。两台的 state、logs 等 SQLite 与 WAL 均在各自的本地 ext4，账号目录里没有 SQLite。
#                搬迁另在 dgx0014 的隔离环境实测：旧目录引用已登录的测试凭据，搬入 host/dgx0014/accounts 后
#                登录仍可用。审核已打包的 managed-run SessionStart，首条消息后 Job 登记的编号与 Codex 会话文件一致。
#
#   第 5b 片交接记录（2026-12-16）  agent-review-2 的 5b 收尾提交为 deacd7b，最终复跑 187 项单测通过。
#     接手目录为 /home/aor/Infra/.claude/worktrees/agent-review-2。下一片从下行「6 协议与 Role」、
#     本文件的「修订」「第 6 片的验收场景」和「否掉的做法」入手；按场景先写测试，每步通过后在本地提交。
#     dgx0014 的临时 Nix 环境保留在 /data/aor/agent-review-5b，入口是该目录的 ./ns；
#     work/build.out 记录 5b 基线的 activationPackage，work/src 是 8e1095d 的快照。验第 6 片时使用新提交构建。
#     共享账号实测使用私有临时目录，实体的正式 sharedAccounts 配置见 aor@turbo-ai/default.nix。
#     上一批测试会话已收尾；下一批真实模型验收先列项目和会话数，等用户同意。switch 由用户执行。
#     分支只在本地提交。stash 中 12-03 的 hwstat 半成品与受管 Run 无关，继续原样保留。
#
#   6 协议与 Role  已实现。规则见正文，验收场景见下。Main Run 以 runs/r1/ 为 Run 目录；运行协议拆成两半并各自送达，
#                向下的一半写成与 harness 无关、各 harness 各补一段；三个 Role 的说明只留职责；新增 feature；
#                去掉 Playbook（playbook/、两个 harness 的 Playbook 插件、harness 表的 plugin 字段、
#                launch.command 里加插件的一段；Codex 的 managed-run hook 插件保留）和 Task（begin、finish、
#                task.json、tasks.py）；名额（状态在这一代 meta 的 Job 摘要里、锁内检查）、pause、unpause，以及所有
#                取得占用登记的入口对 Job 状态的复核；show 补全纯查看（树、审阅过期的现场计算），resume 自己
#                对账；只读不能委派的求值期检查。
#                同步改：仓库 AGENTS.md 里提到 Playbook 的两处、trait/cli/agent 的动作表和帮助、Codex 的放行
#                规则（去掉 begin、finish，加上 pause、unpause）。做完之后深度仍是 1：feature 只能直接启动，
#                orchestrator 的委派权里先不加它
#                dgx0020 本机：191 项单测通过，Nix 的 checks.x86_64-linux.agentctl 构建通过。
#                aor@turbo-ai 求值确认两套 harness 都渲染四个 Role、只读 Role 从 Run 目录启动；
#                隔离的真实 Rex 配假 harness，确认暂停提示送达，重启 server 后接回同一个 Job 且仍是 paused。
#                Codex 0.174.0 的本地 sandbox 探测：从 src/ 发布 blocked → send → done，两份回报同轮；
#                从 runs/r1/ 能写审阅笔记，写 Root 被文件系统拒绝。
#                dgx0020 的真实会话（Claude Code 2.1.337、Codex 0.174.0）：两个 harness 均完成
#                orchestrator 委派审阅、feature 落 spec.md 并提交和审阅、无委派的 feature 交付、
#                从 src/ 启动的只读 reviewer 写 runs/r1/ 且被拦截写 Root。Claude 的暂停通知送达，接回后
#                Job 和会话编号未变且仍暂停。Codex 的 pause / unpause 无确认提示，写的 implementer 从 src/
#                在原沙箱发布 blocked，经 send 后在同一轮发布 done。实际多 Rex 会话发现 spawn 要显式指定
#                调用者所在会话，修复见 2b90bf4；修后 Nix agentctl check 的 191 项通过。
#                补验：审核隔离 Codex 的 4 个 managed-run hook 后，真实 SessionStart 写入 Job 的会话编号，
#                与 Codex 的 session_meta 和对应会话文件名一致。Lustre 上 dgx0020、dgx0014 通过同一个
#                起跑信号并发：run 与 run、run 与 unpause 各只有一个成功，另一方收到当前名额持有者。
#                dgx0014 的 Rex 入口和进程仅供本次验收，结束后清理。
#   7 委派树     已实现并通过三层验收，orchestrator 可委派 feature。Run 记录 parent 和 delegates，协议编号为 3。
#                dgx0020：201 项标准库测试。用 aor@turbo-ai activationPackage 的 infra、配套 attention hook、
#                临时 Git 仓和独立 Rex server 跑假 harness：三层委派、兄弟写互斥、越级 send 拒绝、子树
#                回报的 HEAD 对比、数量与深度护栏、账号与 harness 限制均通过。两次并发 wait 只消费一次
#                深层 attention，等待其它直接子 Run 也能收到。Rex 重启接回三层，逐级 send 成功。
#                手动关中间层后叶子仍挡住兄弟；注入关闭失败时保留占用，重试成功。暂停开窗请求并强制
#                回收，晚到的窗口也被清掉。
#                真实 Claude Code 2.1.346：两次日期查询由用户分别确认；r3 提交 e3e34c3，r2 的回报记录
#                包含该提交。并发 wait 只向一个主层等待者报告权限框，等待另一支时也能收到。
#                重启后各层的会话恢复，逐级 send 成功；已 exited 的叶子提前接回被拒，上级继续后手动恢复成功。
#                恢复时要等 Claude 输入界面就绪：一次过早的 send 将消息留在输入框，需要再按一次回车。
#                对隔离 Rex 注入关窗失败和开窗暂停，对真实回报进程在发布前暂停；重试后仅余主窗口，
#                无残留占用，迟到的回报未改变 closed 状态。
#   8 Codex 中间层  已实现，Codex 可承载有委派权的 feature。dgx0020：202 项单测通过。Codex 0.174.0 的真实 sandbox 从 src/ 启动，
#                仅放行 src/ 与 feature 自己的材料目录：写 Root 失败，叶子持有占用时 done 被拒，
#                blocked 成功，send 后叶子回报，feature 随后在原沙箱回报 done。
#                带委派权的回报持本代共享锁，避免与 spawn/send/close 并发；过期占用由控制动作清理。
#                仓内私有 Nix store 构建了 aor@turbo-ai 的 activationPackage，agentctl check 的 202 项通过。
#                用该产物的 infra、attention hook 和真实 Rex 配假 harness 验过三层恢复、逐级 send 和回收。
#                首批三个真实 Codex 0.174.0 会话：两层同时前台 wait；重复写委派、越级 send、提前 done
#                均被拒。叶子提交 45fbf5f，feature 从 src/ 发布 blocked，收到主层 send 后在同一轮发布
#                done，两个 Run 的回报都包含该提交。feature 回报后再 spawn、用户直接 send 叶子均被拒。
#                本机已激活的旧 managed-run hook 将叶子会话编号写入旧布局。
#                另用私有 store 的 Codex 0.177.3 与配套 hook：三个会话编号都写入本代记录，Rex 选中了
#                三个受信的恢复命令。r3 的日期查询停在真实权限框，主层 wait r2 返回 r3 和正确的 pane。
#                用户单次允许 date -u 后重启 Rex：三层的会话编号和 pane 保留，各自 PID 更换，两支占用仍在。
#                主层 send 唤醒 feature，feature 查看并 send 唤醒叶子；叶子在原对话回复 ready。
#                另让两个子 Run 退出并对账：叶子提前 resume 被拒；接回 feature 并由主层 send 后，
#                手动 resume 叶子成功，恢复原会话，状态为 interrupted。再次逐层 send 后，叶子和 feature
#                均在第 1 轮回报 done。feature 曾为 report 多申请一次提权；取消后在原沙箱发布成功，
#                Codex 的委派说明现已明确 report 在默认沙箱内执行。
#                收尾（2026-12-17）：第 8 片实现见 80e17b7。最终 activationPackage 的 harness 表中
#                Codex 开放委派，cc-claude 仍关闭；已用包内 infra 和真实 Rex 复跑恢复与回收。
#                验收 Job 已停止，两支占用均释放。部署时由用户 switch，以一并启用匹配的 hook 和规则。
#   之后         fix、study、watch 这几个流程 Role：内容和方向等用户定；watch 还需要可靠的事件唤醒。
#                attention 直接通知用户的渠道（桌面通知或 Rex 提示），不依赖 Main Run 正在 wait。
#                原地换 Role（同一段对话重启后换成流程 Role）：要先实测换掉系统提示之后的行为。
#                逐个验证并修复各 harness 环境的委派能力，cc-claude 优先（现在它的 Delegated Run 不能委派，
#                也不能当 Main Run，原因见 ../account/cc-claude.nix）。
#                spawn 的分屏：要改成按 pane 开和关，并验证关闭、强制清理、重启接回都只作用于目标 pane
#                （agentctl/rex.py 和 runs.py 的 TODO）。
#                替用户建 worktree 的显式入口（2026-12-15 定为要做，未排片）：例如 `run --worktree <分支>`，程序
#                建 worktree 再以它为 Root 启动 Job；不带参数时行为不变，Root 的定义不动。要定的：worktree
#                放哪（不能在已有的 Root 之内）、谁清理、bare 布局与一般的仓各怎么放
#                项目范围（2026-12-15 定为暂不建）：Root 之上、同一个代码仓的各个工作区共用的那一层，定义为 git
#                公共目录（`git rev-parse --git-common-dir`）对应的项目，bare 布局和一般的仓加手动 worktree
#                因此是同一个定义。Root 仍然是工作区，Root 的规则不变。暂不建的原因：现在记在 Root 上的内容
#                （占用登记、名额、锁、代号、干净检查、HEAD 对比、Job 记录）都只属于一个工作区，Job 编号和
#                Root 索引已经在本机状态目录；分支之间的依赖是 git 自己的事实，跨 Root 的 Job 协调是另一项
#                功能。等有使用者时再定存放位置，届时要满足：不叫 .infra-agent（嵌套检查靠这个名字向上找）；
#                它在所有 Root 之外，各 harness 的沙箱要单独放行这一个目录，不能放开整个顶层（兄弟工作区都在
#                里面）；只放只追加、写完不改的内容，可变的共享状态会成为跨版本必须稳定的约定，还要多一把锁
#   待办         ~/.local/share/infra-env/ 要不要搬到 ~/.infra/env/：搬的话每个已绑定的代码仓都要重新绑定，
#                等用户决定（trait/env/runtime/devenv.nix 开头）。
#                bare 布局的仓怎么用 Env：现在的 `infra env bind` 是按一般的仓设计的，开发环境、配置和缓存
#                跟代码版本有关，不能直接在 worktree 之间共用。等有 bare 布局的仓需要 Env 时再分析。
#                worktree 删除后 Job 记录丢失：.infra-agent/ 经 info/exclude 忽略，`git worktree remove` 不报错，
#                连同里面的 spec、issues、证据一起删掉（git 2.56.1 实测），本机登记里留下指向不存在目录的 Job。
#                取决于 worktree 会不会被删：bare 布局的 worktree 合并后就删，一般的仓手动加的 worktree 也一样，
#                只有主工作区没有这个问题。候选做法三个，未定：stop 之后把记录归档到项目范围（见「之后」，它是
#                项目范围的第一个候选使用者）；stop 之后由用户导出到指定目录，本机登记记下导出路径；Job 存活
#                期间用 `git worktree lock --reason` 挡住误删（只防误删，不代替归档，不动用户自己加的锁）。
#                上面 bare 布局的 Env 是同一个形状的问题（绑定属于项目，缓存属于工作区），到时一起定
#                Infra 自己的 worktree 建在主工作区之内（Claude Code 的 .claude/worktrees/），按目录禁止嵌套，
#                它们和主工作区不能都跑带 Role 的 Job（.infra-agent/ 在 stop 之后也留着）。要不要换 bare 布局、
#                或把 worktree 建到仓外，等用户决定
#   收尾         各机器都 switch 过之后删掉下面的一次性搬迁 agentStateMove；容器的 container.sh 若肯多透传
#                INFRA_AGENT_JOB / RUN / ROOT，cc-claude 的启动器就不必照抄它的命令
#
# ── 修订（2026-12-15 定，同日按四轮外部审阅调整；第 6 至 8 片已实现；取舍见上面的「否掉的做法」与「代价」）────────
#
# 委派权只由 Role 的 delegates 决定，命令行不能调整。--bare 不带 Role、没有委派权、不注入任何文字。
# 流程由 Role 组织：流程 Role 就是一个有委派权、说明里写了步骤的 Role，程序不区分它和别的 Role，术语表里
# 不为它加词。Playbook 和 Task 两个术语删掉；「流程的一次执行」就是流程 Role 的一个 Run：Run 启动即开始，
# 被委派的以 done / failed 的回报结束，直接启动的以向用户交付结束。任何 Role 都可以用 `run --role` 直接启动，也可以被委派，程序不限制位置。
#
# Main Run 和子 Run 同构：第 6 片让直接启动的只读 Role 以 runs/r1/ 为启动目录，与被委派时一样只能写自己的 Run 目录。
# r1 不按子 Run 处理：没有轮次，不持有占用登记，不计入存活数量的护栏，不走子 Run 的回收。
# 完成的含义随位置：Main Run 向用户交付，不 report；子 Run 的 done / failed 结束这一轮，blocked 保留这一轮。
#
# 运行协议按方向分成两半，各自跟着决定它的东西走：
#   向下  怎么 spawn / wait / show / send / close；子 Run 还持有占用登记时（running、blocked、interrupted）
#         自己不改项目文件，写自己的 Run 目录不算；被接回、收到 send 或 unpause 之后先 show 对账自己的
#         子 Run，把 interrupted 的逐个处理掉再继续；护栏触发时怎么办（见下）。
#         正文归本 aspect，与 harness 无关：只写「等待并核对结果」，后台通知还是前台阻塞、命令怎么写由各
#         harness 渲染 Role 时补充（Claude 也补一段，不再是按 Claude 写、别的 harness 覆盖）。两段都按
#         「delegates 非空」接在 Role 说明之后。
#   向上  做完必须 report，正文先写结论；回报之后留在原地，收到新指令做完后再次 report；范围不清、需要对方
#         决定、操作被拒绝而无法继续时按 blocked 回报，不换写法绕过。由程序在 spawn 时写进初始输入，和
#         Root、Workdir、本 Run 的目录放在一起；run 启动的不带。
# Role 的说明只写职责，不写「你是 Main Run」「你是 Delegated Run」，也不重复协议。Role 之间不做继承：
# 要共享的文字定义成 Nix 的值，在各自的 instructions 里引用。
#
# Role 集合：
#   orchestrator  委派权 feature、implementer、reviewer。通用的调度入口：不走流程、又想自由调用各个 Role 时用。
#   feature       新增。写；委派权 implementer、reviewer。说明是原 playbook/feature/SKILL.md 的步骤去掉 begin 和
#                 finish，对面一律写成「交给你这件事的一方」：目标不清时能直接对话就问，不能就按向上协议回报
#                 blocked。目标写进它自己的 Run 目录下的 spec.md（当 Main Run 时就是 runs/r1/），不再一个
#                 Job 一份。
#   implementer、reviewer  职责不变，说明里删掉 report、留在原地、被拒绝怎么办这三条（移到向上协议）。
# 求值期检查：access = "read" 的 Role 的 delegates 必须为空。只读的 Run 在沙箱里做不了 spawn（要写 Root 的
# 占用登记、本机状态目录，还要连 Rex 的 socket），需要拆分时用 harness 内置的子 agent。能委派的因此一定是
# 写的 Run，「子 Run 的读写级别不超过父 Run」自动成立。
#
# 一个 Root 最多一个执行中的非只读 Job（Task 锁去掉之后，跨 Job 的保护就是这一条）：
#   非只读    Main Run 的 Role 有写权限。只读 Role 的 Job 和 --bare 不占名额，也不受这条限制。
#   执行中    既没有 paused 也没有 stopped；Main Run 的进程不在了仍然算。别的主机启动的 Job 同样占名额。
#   状态      active / paused / stopped 只以这一代 meta 里的 Job 摘要为准，在这一代的锁内检查并写入。本机登记只放
#             进程号、会话编号这类本机才有意义的东西——hook 和启动都会把它整份重写。只有归属主机能改状态，
#             别的主机只指出该去哪台机器。run 取得名额之后启动失败，把名额放掉。
#   检查      run 和 unpause 在名额被占时拒绝，指出是哪个 Job、什么 Role、哪台主机，并给出 pause 和 stop
#             的命令（别的主机上的指出归属主机）。不占名额的 run 只列出这个 Root 下已有的 Job，照常启动。
#   pause     用户和该 Job 的 Main Run 都能调用，Main Run 的进程不在时也可以。两个前提，不满足就拒绝，不设
#             --force：没有 Run 持有占用登记（列出是哪几支挡着，逐支 close）；工作区干净（判据同委派写之前
#             的检查，提示先提交或 stash）。同时记下各仓的 HEAD。
#             暂停期间这个 Job 的 spawn 和 send 被拒绝；需要取得占用登记的接回也被拒绝，pane 里留一句
#             「unpause 之后再 resume」，之后要手动接回或 close 重新委派（Rex 对一条恢复记录只试一次）。
#             不需要占用的接回照常：回报过的 Run、Main Run 本身，状态不变。
#             Main Run 自己不改项目文件只靠协议：pause 的输出写明「继续之前不要再改项目文件」，由别处调用
#             而它的 pane 还活着时把这句话发进去——这不代表它正在执行的命令已经停下。说明随动作送达，所以
#             没有委派权的写 Role（直接启动的 implementer）也收得到。
#             paused 不随进程变化：Rex 重启接回之后仍是 paused。
#   unpause   调用者同 pause，做和 run 相同的名额检查；输出暂停期间各仓 HEAD 的变化并要求先核对。它和 resume
#             没有先后要求：Main Run 不在时 unpause 只改状态、占上名额；resume 一个 paused 的 Job 把对话接回、
#             仍是 paused，并提示继续工作前执行 unpause。resume 保持原义（把进程接回来），不兼任取消暂停；
#             stopped 的拒绝；不带编号而候选不止一个时要求给出编号。
#   unlock    第 6 片移除 Task 锁后，仍按正文规则清除本代占用登记；名额随 Job 状态保留。归属
#             主机离线、它的 Job 占着名额时，别的主机放掉名额的办法是整代重置（见「换代」）：不设只放掉
#             一个 Job 的终态，否则原主机回来后会有两个能写的 Job。
#   并存      只读的 Job 和执行中的写 Job 并存时，它的审阅标注「期间同一个 Root 有执行中的写 Job」：写的一方
#             改了文件还没提交时，HEAD 和轮次都看不出来。标注是锁内写下的、不撤销的重叠标记，不从当前状态
#             现算：只读 Job 启动时已有执行中的写 Job，或者它未 stop 期间有写 Job 执行 run 或 unpause，就
#             记上——写的一方之后又 pause 了，标注也还在。直接启动的 reviewer（r1 没有轮次）按启动到 stop
#             这一段算。
#   范围      这条保证的是受管控制动作的名额，和程序观察到的仓库变化。--bare 默认有写权限却不占名额，和日常
#             的 claude、codex 一样，它的写入归不到任何 Job。
# 典型用法：Job1 做到一半，提交或 stash 后 pause → 同一个 Root 里 run 出 Job2 修它依赖的问题 → Job2 stop 或
# pause → Job1 unpause，按输出核对：HEAD 已被 Job2 推进，此前的审阅标为过期。历史回报不改写，Job1 暂停前的
# 回报记的仍是当时那一轮的 HEAD 变化。
# 同时进行的并行开发仍然用各自的 worktree，每个是一个 Root。需要并行的开发仓用 bare 布局（`infra repo clone`）：
# worktree 是项目目录下的子目录，记录在各自的 .infra-agent/ 里；一般的仓的一份检出同一时间只有一个写的 Job。
# worktree 的路径不能落在另一个 Root 之内（feat/a 和 feat/b 共用一个普通的父目录不算）：外层只要还留着
# .infra-agent/，哪怕 Job 都 stop 了，内层也会被嵌套检查拒绝。info/exclude 在 worktree 之间是共用的一份
# （bare 布局下是 .bare/info/exclude），各自在顶层匹配 /.infra-agent/；锁、HEAD 对比、干净检查都经
# `git -C` 查询，不要求工作区里的 .git 是目录。
#
# 委派是一棵树，根是 Main Run：
#   互斥      只在同一个父 Run 的子 Run 之间：要么若干读的，要么只有一个写的。一支是否占用看整棵子树：
#             一个 Run 自己或它的任何后代持有占用登记，这一支就算占用——父 Run 退出之后，它还活着的孩子
#             仍然挡住冲突的兄弟。父 Run 自己的写入不走登记，只靠向下协议。干净检查沿用。
#             一个 Run 的回报对它整棵子树负责：记录的 HEAD 变化包含子树里所有提交，要看哪一层改了什么得
#             逐层 show。Main Run 自己的提交不经过登记，从 HEAD 对比里分不出来。
#   激活      只有 running 的父 Run 能 spawn 或 send（Main Run 则要求 Job 是 active），在 Root 的锁内复核。
#             回报过的、blocked、interrupted、exited 的都拒绝：要它继续，由它的上级 send。
#             所有会取得占用登记的入口都做这个复核，连同 Job 的状态一起：第一次进入 pane、接回 exited 的
#             Run、新一轮的 send、延迟完成的 spawn。
#             委派权记在 Run 自己的记录里，和它的提示词在同一时刻取值。
#   指令      send、close、wait 的对象只能是自己直接委派出来的 Run。用户可以 attach 到任何一层的 pane、
#             stop --force 终止整个 Job；用户对深层 Run 的 send 同样受「激活」约束。
#             list 照旧列 Job；show 谁都能看整棵树，不带参数时是调用者所在的 Job。
#   show      只读记录：不对账、不写任何文件、不开写锁，所以只读的 Run 和别的主机都能用。有效的占用登记、
#             审阅是否过期都现场算出。能可靠看到归属主机进程时，进程已经不在而尚未对账的 Run 显示为
#             「进程已不在，尚未对账」；别的主机和容器里显示记录里的状态并注明「存活未核实」。
#             落盘的对账留给归属主机上的控制动作（spawn、send、wait、close、stop、pause、unpause、resume），
#             这些动作都检查归属主机；journal 里的事件因此可能晚到下一个控制动作。resume 自己对账，不依赖
#             先执行 show。
#   回报      下面还有 Run 持有占用登记时，report done / failed 被拒绝，blocked 允许。带委派权的 Run 回报时
#             在 Root 的锁内做这个检查并改状态，和「激活」互斥；没有委派权的 Run（只读的 Role、implementer）
#             没有孩子，回报照旧不拿锁、只写自己的 Run 目录——按 Run 记录里的委派权判断，不按读写权限。
#   回收      close 一个下面还有活着的子 Run 的 Run：拒绝并列出，--force 才连同子树关掉。强制关闭先在锁内
#             封住这一支（正在开标签页、接回、投递的都算），再从叶子往上关，核实 Rex 的结果之后才释放占用
#             登记；某一个关不掉时保留它和祖先的登记，可以重试。pane 确实已经不存在的按已经关掉处理。
#             登记了但没有窗口编号的不能这样算：可能是没开出来，也可能是请求还在途、或窗口已建而编号没落盘。
#             等到结果，或者留给可重试的清理，拿到晚到的窗口编号后由它关掉。封锁记在 meta 里：叶子的回报
#             只发布到它的 Run 目录，消费时在锁内看到封锁就不认，晚到的回报不能让终态复活。
#   护栏      同时存活 6、累计委派 30 按整个 Job 算，覆盖整棵树；一个 Run 的轮次 5 不变。这三个可以越过：
#             中间层触发时按 blocked 向上回报，逐层传到 Main Run 由它问用户；同意后用 send 把答复逐层传回
#             去，由原来那个 Run 带 --over-limit 重试。同意经过几层转述，程序仍然无法验证。
#             新增深度护栏，默认 3（Main Run 的子 Run 是第 1 层），是硬上限，不接受 --over-limit：Role 之间
#             谁能委派谁可以成环，不在求值期禁止，碰到深度上限就说明在绕圈。要更深的链改 settings。
#   attention 状态变化：每一层的 wait 都只对调用者指定的、自己直接委派的 Run 返回。attention：只有 Main Run
#             的 wait 扫整个 Job 的所有 Run（不管参数列的是谁），以 attention 返回并指出实际的 Run 和 pane；
#             中间层的 wait 不看标记。「提示过哪一次」原子地记在 Main Run 的 Run 目录，按 Run 和标记出现的
#             时刻去重，同一个 Main Run 的两个 wait 也只报一次；同一次停顿里 hook 重复触发时保留原来的时刻。
#             wait 不写子 Run 的 attention.json：它由那个 Run 的 hook 写，程序只在 Run 的状态变化时清掉。
#             show 始终显示当前的标记。只保证 Main Run 正在 wait 时送达。
#   环境      Role 能委派不等于这次启动的环境能委派。账号和 harness 各有一个字段声明「它的 Delegated Run
#             能不能委派」；spawn 一个带委派权的 Role 到声明为否的环境时拒绝并说明。cc-claude 为否（容器里
#             看不到宿主机的进程，一对账就会把还在跑的孩子记成 exited）；Codex 已通过中间层验收，可以承载有委派权的 Role。当 Main Run 不受这个字段影响。
#   恢复      自上而下逐层唤醒：Main Run 对账后 send 让中间层继续，中间层按向下协议对账自己的子 Run，再重新
#             wait。「继续还是关掉」仍由直接上级决定，程序不自动让被打断的 Run 继续。
#             pane 回来的次序不定。仍持有原占用的 Run 照常接回；已经记为 exited、要重新取得占用的，父 Run
#             还不是 running 时被拒绝（「激活」），而 Rex 对一条恢复记录只试一次：父层恢复并获准继续之后
#             手动 resume 它，或者 close 后重新委派。不为了让它自动回来而放松父状态的检查。
#             中间层 exited 而子树还在：孤儿不由上一层接管，上级对它 close --force 连同子树清理，按需要重新
#             委派；已经提交的成果留在仓里，从 HEAD 对比里看得到。
#   布局      每个 Run 一个标签页，名字仍是「Role·票据或简短说明」，不加层级前缀。分屏推迟，见「之后」。
#
# 第 5b 片的验收场景（临时仓，前两层为主）：
#   1. run 之后 Root 下有 lock、current（协议编号、代号）、meta/<代号>/ 里的 Job 摘要和 jobs/<job>/runs/r1/；本机
#      登记记下代号；Root 登记处有这个 Root。
#   2. 协议编号相同、改了 Role 提示词的另一份构建 switch 之后：原 Job 照常 show、spawn、resume，resume 用上新的
#      提示词，不要求重置。
#   3. 协议编号不同的构建：对这个 Root 的 run、spawn、send、resume、wait、begin、finish、close、stop 都被拒绝并
#      提示重置；accounts、login 和 --bare 不受影响；hook 回报静默不写；show 给出 current 的内容和材料路径。
#   4. 重置：预览的内容齐全；确认后 current 指向新一代，旧代目录原样还在；确认期间另一次重置已经发生，这次
#      作废；受管 Run 内调用被拒绝。用另一个只装了新版本的主机名做一遍（本机没有旧程序，不只是换个主机名）。
#      建新一代的中途退出：current 仍指向旧代、可用；替换之后退出：新代可用。
#   5. 接续：重置后 run 给出旧 Job，新 Job 编号不同，Main Run 的初始输入里有旧材料的路径；新的产出写在新目录。
#   6. 晚到动作：分别停在旧 wait 的两次轮询之间、Rex 已建窗口而编号还没落盘、叶子已写正文还没发布回报、旧
#      Main Run 的会话 hook 已读本机登记还没写回，这四处；另有三条不拿锁的入口：旧容器里的 report、旧 Claude
#      settings 引用的 hook、新的 Codex hook 收到旧环境。换代并启动新 Job 之后放行。新一代的 meta、新 Job 的
#      材料、本机登记都没有被旧代写到；Rex 分开看：新 Job 的窗口没有被碰，旧请求建成的窗口有人收尾。另用
#      受控夹具在旧的写入开始前删掉它的代目录，再放行 store 的 write、append、locked：代目录没有被重建。
#   7. 同协议重置之后回到原主机：旧 Job 的 resume（含不带环境变量的旧恢复命令）被拒绝，不会启动新 Job；stop
#      只清本机登记和 GC root；新 Job 和 Root 的内容不变。连续重置两次之后 show 最早的那个 Job：标明它属于
#      已失效的一代，当前一代的建立信息另行标出；本机 stop 之后仍能经外层的定位记录找到旧材料。
#   8. 结构化回报：只读 Run 在沙箱里依次回报 done、failed、blocked，控制端都按本代当轮的回报对账，同一份不消费
#      两次；上一代留下的回报文件被忽略。写 Run 回报时记下的 HEAD 是回报那一刻的。对账之前第二次 report 被
#      拒绝；blocked 收到答复之后同一轮再回报成功；发布与 close --force 交错、发布后进程立即消失，结果都确定。
#   9. 第一次部署：Root 顶层有旧的 task.json 或占用登记时建第一代被拒绝，列出 Job 和主机；用新程序 stop 之后
#      仍被拒绝，提示写明原因；带 --force 后建成，旧文件内容没有变。用第 5 片留下的真实记录：旧格式的本机登记只能 stop，stop 不碰 Root。
#  10. Root 的取法：在同一份检出的两个兄弟子目录各 run 一次，得到同一个 Root，记录在检出顶层；Main Run 真实的
#      cwd、激活目录、恢复上报都是各自的子目录，从别的目录显式 resume 之后同样。Codex 从子目录启动的写子 Run
#      回报 done 和 blocked 都成功。bare 布局的顶层和 .bare/ 里 run 被拒绝、不留下任何文件，随后两个 worktree
#      各自 run 成功。不在 git 仓里的目录照旧。
#  11. 嵌套：先外后内、先内后外都被拒绝，后者用两个主机名共用一个状态目录跑；父子同时第一次启动只有一个成功，
#      跨节点的锁用两个真实的 Lustre 客户端各跑一次；精确停在「父已登记、.infra-agent/ 还没建」再启动子，
#      再把父子次序反过来跑一次；两个主机名各有一份同名的私有目录、共用状态目录时，别的主机的登记不被清；第 5 片已在内层留下 Root，第一次用 5b 从外层启动被拒绝
#      （补录）；中途退出的「建立中」登记不被别的启动者清掉；目录确实删掉的过期登记不挡启动，本机看不到的
#      挂载不被清掉。Root 在 sharedPaths 之下而状态目录不在时出现提示、照常启动。
#  12. 编号：两个主机名在同一个 Root 上强制抽到同一个候选编号、同一台机器的两个 Root 也一样，都不撞；Root 下
#      已有材料目录的编号不会再分出去。两个主机名共用状态目录：默认账号 HOME 和 hook 入口互不覆盖；指定共享账号目录时一次登录供两台主机使用，SQLite 目录独立；各自只核对
#      本机的存活，list 分清本机和别处；搬迁前已经登录的具名账号搬进 host/<主机名>/ 之后登录仍在、Codex 的
#      SessionStart 照常回报，要重新审核 hook 时给出提示；B 上 show A 的 Job 不写任何东西，wait 被拒绝，resume 不探测 B 上同号
#      的进程和 pane；容器里能回报，不对账宿主机的进程。
#  13. 改了 meta 或回报的格式而没改协议编号：单测失败；blocked → send → done 的行为样例照常通过。
#
# 第 6 片的验收场景（临时仓）：
#   1. `infra agent run`：系统提示里有向下协议和 harness 的补充，`/` 的列表里没有 infra:feature；begin、
#      finish 已不存在；Root 下已有 runs/r1/，它不计入存活数量，也不挡 pause 和 stop。
#   2. 它委派 reviewer：初始输入里有向上协议，reviewer 的 Role 说明里没有 report 的规则；它照常 report。
#   3. `infra agent run --role feature`：按步骤明确目标、把 spec.md 写进 runs/r1/、实现并提交、委派 reviewer、
#      对账。另跑一次不委派任何子 Run 的：同样落下 spec.md 并向用户交付。再从 src/ 直接启动一次（Codex 也跑）：
#      它写得到自己的 runs/r1/spec.md——这和子 Run 的 report 是两条不同的写入路径。
#   4. `infra agent run --bare`：没有任何注入，Root 下没有新目录，spawn 被拒绝。
#   5. 名额：同一个 Root 里再 run 一个写的 Role 被拒绝，提示里有 pause 和 stop；第一个 pause 之后成功。
#      第二个执行中时对第一个 unpause 被拒绝，第二个 stop 之后成功。别的主机名下的 Job 同样占名额。
#      两个 run、或 run 和 unpause 并发：只有一个成功（在目标的共享文件系统上实际跑）。run 取得名额后启动
#      失败：名额已放掉。一次晚到的会话编号 hook 不会把 paused 改回 active。
#   6. pause：有持有占用登记的子 Run 时被拒绝并列出是哪几支；工作区不干净时被拒绝；暂停期间 spawn、send
#      被拒绝；Main Run 自己调用和用户在别处调用都可以，后者在 Main Run 的 pane 里留下说明；Rex 重启后仍是
#      paused。直接启动的 implementer（没有委派权）被暂停时同样收到说明。
#   7. Main Run 的进程不在时：pause 一个 active 的 Job 成功；resume 一个 paused 的 Job，对话回来、仍是 paused、
#      有提示；unpause 只改状态；两者先后都可以。resume 一个 stopped 的 Job 被拒绝。
#   8. 先让一个写的子 Run 记为 exited，pause，另起一个 Job；这时 Rex 接回那个子 Run：被拒绝，pane 里有说明，
#      占用登记没有变。已经回报 done 的子 Run 这时接回成功，状态不变。
#   9. `infra agent run --role reviewer`：在 runs/r1/ 启动，它知道原来的 Workdir，让它写 Root 被沙箱拦下（指令
#      里写明是验收）；
#      它可以和一个执行中的写 Job 并存，它的审阅带「期间有执行中的写 Job」的标注。写的 Job 在它工作期间
#      unpause、改一个已跟踪文件：这时 pause 被拒绝；还原该文件、HEAD 不变，pause 成功，之后才 show：标注仍在。
#  10. show 纯查看：只读的 Run 里执行成功，Root 下没有任何文件变化；reviewer 回报后立刻看得到；随后两个
#      控制动作并发对账，journal 里只补一条回报事件。别的主机名下看到的是「存活未核实」。恢复分三种跑：
#      只连续 show、不 show 直接 resume、先经控制动作落盘再 resume。别的主机上 wait 被拒绝。
#  11. 给一个只读的 Role 加上 delegates：求值失败并指出是哪个 Role。
#   Codex 上重跑 1 到 3，确认不带 Playbook 插件之后补充说明仍然生效、managed-run 的 hook 插件还在（会话编号
#   照常回报）、pause 和 unpause 不弹批准。另验一处现有的隐患：Codex 的 implementer 在 Workdir 是 Root 的
#   子目录时回报 done 和 blocked 各一次（此前只验过只读的），两次都成功才算通过；不成功就在这一片修。
#
# 第 7 片的验收场景（临时仓；先用假的 harness 和验收专用的 Role 表在前两层跑完全部，再用真的 Claude 跑
# 1、2、3、5、6；都通过之后才把 feature 加进 orchestrator 的委派权）：
#   1. orchestrator 委派 feature，feature 委派 implementer：implementer 工作期间 feature 再委派写的 Run 被拒绝；
#      orchestrator 对 implementer 执行 send 被拒绝；show 在两层都能看到整棵树。
#   2. implementer 还没回报时 feature 执行 report done 被拒绝；implementer 回报 done 之后成功，记录的 HEAD
#      变化包含 implementer 的提交。这时 implementer 进程还在、没有 close：feature 再 spawn 被拒绝，用户对
#      implementer 执行 send 也被拒绝，原因是它的父 Run 已经结束这一轮。implementer 自己的回报没有拿 Root 的锁。
#   3. 让 implementer 停在权限确认框上：orchestrator 的 wait 以 attention 返回并指出它的 pane，feature 的 wait
#      不返回。两层同时 wait、orchestrator 自己同时开两个 wait，同一次都只报一次；同一次停顿里 hook 重复
#      触发不会再报；标记清掉后再次出现会再报；orchestrator 在等另一个直接子 Run 时仍然收到。
#   4. 累计委派的护栏设小：feature 的 spawn 被拒绝，它按 blocked 回报；orchestrator 转告用户，同意后 send
#      回去，feature 带 --over-limit 重试成功。深度护栏设为 1：feature 的 spawn 被拒绝，带 --over-limit 也拒绝。
#   5. 重启 Rex，各 Run 仍持有原占用：三层都被接回；orchestrator send 让 feature 继续，feature 对账后 send 让
#      implementer 继续。另跑一次 implementer 已记为 exited、它的 pane 先于 feature 回来：被拒绝，pane 里有
#      说明；feature 恢复并获准继续之后手动 resume 它成功。
#   6. 手动关掉 feature 的标签页：它记为 exited，implementer 仍在；这时 orchestrator 委派一个写的兄弟被拒绝，
#      close 被拒绝，close --force 从 implementer 起关掉，占用登记释放。分开跑三种情况：Rex 关闭失败（它和
#      祖先的登记保留，重试成功）、pane 已经不存在、登记了但标签页还没开出来。并发执行 spawn 和
#      close --force：不会留下没有上级的活 Run，也不会留下没人关的标签页——测试要能停在「Rex 已建窗口、
#      编号还没落盘」和「叶子的回报已准备、还没发布」两处，后一种发布之后终态没有复活。
#   7. 把 feature 委派到不支持再委派的账号（cc-claude）或 harness：被拒绝并说明原因。
#
# 第 8 片的验收场景（Codex 当 feature，即中间层；通过后把 Codex 的「能不能委派」改成是）：第 7 片的 1、2、5，
# 外加两层都在前台 wait、深层的权限确认、feature 回报 blocked 之后收到 send、Workdir 不是 Root 时带委派权
# 的回报（要拿 Root 的锁）。
#
# 验收分三层，越往后越贵、跑得越少：
#   1. 标准库 unittest，放 agentctl/tests/，用假的 harness 条目和放在 PATH 最前面的假 rex 脚本；同时挂成
#      flake 的 checks.<system>.agentctl 单独构建。
#   2. 构建 home 的 activationPackage 但不激活，用产物里的 `infra agent` 在临时 git 仓里跑；Rex 是真的，
#      harness 仍是假的。
#   3. 真的 Claude 加临时 Root，不碰真实项目。每批开跑前先列出要跑的项目和大约起几个会话，用户同意后才跑。
# switch 只由用户执行。
#
# 第 5 片的验收场景（临时仓；先 switch，Codex 用日常的登录）：
#   1. `infra agent run --harness codex` 进入 orchestrator 对话；输入 `$` 的列表里有 infra:feature。
#      另开一个日常的 codex 会话，列表里没有它。
#   2. 用户选 infra:feature：它执行 begin，再 spawn 一个 reviewer——两条命令都不弹批准、没有因为沙箱失败。
#   3. 它在前台 wait 到 reviewer 回报，show 对账，把审阅结论告诉用户。
#   4. 关掉 Main Run 的 pane，用 `infra agent resume` 接回：回到原来的对话，列表里仍有 infra:feature。
#   5. finish、stop 之后占用登记和 Task 锁都已释放。
#   顺带覆盖第 4 片没验到的：reviewer 用 Codex 时让它试着写 Root（沙箱应当拦下），以及确认框标记。
#   要 reviewer 去写 Root，得在指令里写明这是用户授权的沙箱验收，否则它按 Role 说明拒绝。
#
# 第 4 片的验收场景（临时仓；Codex 的账号先由用户 `infra agent login` 登录）：
#   1. `infra agent accounts` 列出各账号，登录过的显示可用。
#   2. Claude 的 Main Run 委派 `--account <Codex 账号 A>` 的 reviewer：它在新标签页里以 Codex 启动，
#      `codex login status` 在那个 pane 的环境里显示的是账号 A；只读沙箱生效；它 report 后 show 里有回报。
#   3. 同时再委派 `--account <Codex 账号 B>` 的 reviewer：两个 Run 并存，各用各的账号，默认登录没有变。
#   4. 关掉其中一个 pane 再 resume：回到原来的 Codex 对话，账号不变。
#   5. 委派 `--account cc-claude` 的 implementer：它在容器里启动，提交后用绝对路径的 `infra` 回报；
#      委派 reviewer 到这个账号、用它启动 Main Run 都被拒绝。
#
# 第 3 片的验收场景（临时仓；用单独起的 Rex server，不碰日常的那个）：
#   1. Main Run 委派一个 reviewer；`rex block call -b <pane> program_resume_records` 里两个 pane 各有一条
#      trusted 的 `infra agent resume …`，harness 自己的上报不是 chosen。
#   2. 重启这个 Rex server：两个 pane 都回到原来的对话；show 里 reviewer 是 interrupted、占用登记还在。
#   3. Main Run 用 send 让它继续，它做完后 report。
#   4. 让一个 Delegated Run 停在权限确认框上：wait 以 attention 返回并指出 pane，用户回答后标记消失。
#   5. `infra agent attach <run>` 把焦点切过去；stop 之后 GC root 已删除。
#
# 第 2 片的验收场景（临时仓，接在第 1 片的场景之后）：
#   1. Main Run 有未提交的修改时委派 implementer 被拒绝；提交后委派成功，它出现在新标签页并在 Workdir 启动。
#   2. implementer 提交后 report，show 列出它移动了哪个仓的 HEAD。
#   3. 委派 reviewer 审这次提交；Main Run 用 send 把审阅意见发回 implementer，它进入第 2 轮并再次 report。
#   4. show 把第 3 步的审阅标为过期。
#
# 第 1 片的验收场景（临时仓里预置一处有问题的改动）：
#   1. `infra agent run` 进入 orchestrator 对话。
#   2. 用户输入 /infra:feature，它执行 begin，再 spawn 一个 reviewer。
#   3. reviewer 出现在新标签页，审完后 report。
#   4. Main Run 收到后台通知，show 对账，把审阅结论告诉用户。
#   5. 关掉 Main Run 的 pane，用 `infra agent resume` 接回，show 的内容与关闭前一致。
#   6. finish、stop 之后占用登记和 Task 锁都已释放，记录仍在。
{ den, lib, ... }:
{
  den.aspects.ai.automation.settings = {
    sharedPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "实体可见的共享挂载路径，供 Root 与状态目录的位置提示使用。";
    };
    sharedAccounts = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "跨节点共用的具名账号目录。未设置时使用本机的账号目录。";
    };
    maxLiveRuns = lib.mkOption {
      type = lib.types.ints.positive;
      default = 6;
      description = "护栏：一个 Job 同时存活的 Delegated Run 数。";
    };
    maxDepth = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      description = "委派深度硬上限，Main Run 的直接子 Run 为第 1 层。";
    };
    maxRounds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 5;
      description = "护栏：一个 Delegated Run 的轮次。";
    };
    maxDelegations = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "护栏：一个 Job 的累计委派次数。";
    };
  };

  # 第 1 层验收：nix build .#checks.<system>.agentctl
  perSystem =
    { pkgs, ... }:
    {
      checks.agentctl =
        pkgs.runCommand "agentctl-tests"
          {
            nativeBuildInputs = [
              pkgs.python3
              pkgs.git
            ];
          }
          ''
            cp -r ${./agentctl} agentctl
            chmod -R u+w agentctl
            patchShebangs agentctl/tests/fakes
            export HOME=$TMPDIR
            python3 -m unittest discover -s agentctl/tests -t .
            touch $out
          '';
    };

  den.aspects.ai.automation.homeManager =
    {
      config,
      lib,
      options,
      pkgs,
      settings,
      ...
    }:
    let
      limits = settings.ai.automation;

      package = pkgs.runCommand "agentctl" { } ''
        mkdir -p $out/lib
        cp -r ${./agentctl} $out/lib/agentctl
        chmod -R u+w $out/lib/agentctl
        rm -rf $out/lib/agentctl/tests
      '';

      # 账号条目：账号对象（trait/ai/account）说的是「哪种形态」，落到哪个环境变量、哪个目录由它所属的
      # harness 声明（launch.<harness>.account）。两边在这里合成程序用的字段，含义见 agentctl/accounts.py。
      accountEntry =
        name: a:
        let
          how = config.aor.agent.launch.${a.harness}.account or { };
        in
        {
          inherit (a) harness about;
          nested_delegation = a.nestedDelegation;
        }
        // lib.optionalAttrs (a.secret != null) { secrets.${how.secretEnv} = a.secret; }
        // lib.optionalAttrs a.login {
          env = { ${how.home.env} = "{home}"; }
            // lib.optionalAttrs (limits.sharedAccounts != null) (how.home.sharedEnv or { });
          home = { inherit (how.home) base share proof; };
          inherit (how) login;
        }
        // lib.optionalAttrs (a.launcher != null) { inherit (a) launcher; }
        // lib.optionalAttrs (a.requires != [ ]) { inherit (a) requires; }
        // lib.optionalAttrs (a.note != null) { inherit (a) note; }
        // lib.optionalAttrs (a.access != null) { inherit (a) access; }
        // lib.optionalAttrs (!a.main) { main = false; };

      catalog = pkgs.writers.writeJSON "agent-catalog.json" {
        inherit (limits) sharedPaths;
        default_harness = "claude";
        harnesses = config.aor.agent.launch;
        accounts = lib.mapAttrs accountEntry config.aor.agent.accounts;
        limits = {
          live_runs = limits.maxLiveRuns;
          rounds = limits.maxRounds;
          depth = limits.maxDepth;
          delegations = limits.maxDelegations;
        };
      };

      run = "${lib.getExe pkgs.python3} -c 'import sys; sys.path.insert(0, sys.argv.pop(1)); from agentctl.cli import main; sys.exit(main())' ${package}/lib";

      # harness 的 hook 调用的程序（约定见 ../harness/harness.nix 的 aor.agent.attention）。不经 `infra`：
      # 它是胶水，而且 harness 的启动说明在 catalog 里，经带 catalog 的 program 会循环依赖。
      # Main Run 和日常会话在 shell 这一层就返回，不为每次工具调用起一个 python；失败也不让 hook 报错。
      attention = pkgs.writeShellApplication {
        name = "agentctl-attention";
        text = ''
          case "''${INFRA_AGENT_RUN:-r1}" in r1) exit 0 ;; esac
          ${run} attention "$1" </dev/null || true
        '';
      };

      # harness 的 hook 用它回报会话编号（约定见 ../harness/harness.nix 的 aor.agent.sessionReport）。
      sessionReport = pkgs.writeShellApplication {
        name = "agentctl-session";
        text = ''
          [ -n "''${INFRA_AGENT_RUN:-}" ] || exit 0
          ${run} session "$1" </dev/null || true
        '';
      };

      # 不 export PYTHONPATH：run 会把这个进程换成 harness，环境变量会带进 agent 的对话里。
      # INFRA_AGENT_CATALOG 可以由调用者预先给出，验收时用它换上假的 harness 表。
      program = pkgs.writeShellApplication {
        name = "agentctl";
        text = ''
          export INFRA_AGENT_BUILD=${package}
          export INFRA_AGENT_CATALOG="''${INFRA_AGENT_CATALOG:-${catalog}}"
          export INFRA_AGENT_STATE="''${INFRA_AGENT_STATE:-${config.aor.agent.stateDir}}"
          ${lib.optionalString (limits.sharedAccounts != null) ''
            if [ -z "''${INFRA_AGENT_SHARED_ACCOUNTS:-}" ]; then
              export INFRA_AGENT_SHARED_ACCOUNTS=${lib.escapeShellArg limits.sharedAccounts}
            fi
          ''}
          exec ${run} "$@"
        '';
      };
    in
    {
      options.aor.control.automation = lib.mkOption {
        default = null;
        description = "受管 Run 的控制接口；null 表示本机没有这个能力。";
        type = lib.types.nullOr (
          lib.types.submodule {
            options.program = lib.mkOption {
              type = lib.types.str;
              description = "agentctl：`[--env-activate <激活程序>] <动作名> [参数…]`，动作名之后的参数原样交给该动作。";
            };
          }
        );
      };

      config = lib.mkMerge [
        {
          aor.control.automation.program = lib.getExe program;
          aor.agent.delegationProtocol = ''

            用 `infra agent` 委派，动作参数见 `infra agent --help`。
            - 用 `infra agent spawn --role <Role> "<票据>"`。票据要自足，写明范围、交付物、项目路径与证据；
              对方没有这段对话的上下文。委派写之前先提交或 stash 已跟踪文件的改动。
            - 订阅账号和 harness 由用户决定。用户点名才加 --account 或 --harness，用 `infra agent accounts` 查可用性。
            - 用 `infra agent wait <Run 编号>` 等待回报，再用 `infra agent show <Run 编号>` 核对状态和证据。
              记录是唯一真相：写了哪些仓及是否有未提交修改，以记录为准。过期的审阅需要重新核对。
            - 子 Run 还持有占用登记时（running、blocked、interrupted），自己不改项目文件。仍可写自己的 Run 目录。
              恢复、收到 send 或 unpause 后先用 `infra agent show` 核对自己的子 Run，逐个处理 interrupted 再继续。
              interrupted 表示对话已接回，核对进度后用 send 让它继续，或用 close 回收。
            - `infra agent send <Run 编号> "<指令>"` 用于同一票据的返工或回答 blocked。新票据、exited 或上下文
              不可靠时开新的 Run。用完执行 `infra agent close <Run 编号>`。
            - 数量护栏触发时，中间层按 blocked 回报，由 Main Run 征求用户同意，再逐层 send 答复。
              收到同意后由原调用者带 --over-limit 重试。深度上限不能越过。
            - wait 提示另一个 Run 需要用户处理时，指出它的 pane，由用户用 `infra agent attach <Run 编号>` 过去处理。
              权限确认只能由用户回答。用户处理后再次 wait；操作被自动审查拒绝而无法继续时，向用户说明。
            - 暂停后先执行 unpause，再继续改项目文件。核对暂停期间 HEAD 的变化，任务进度和证据写在自己的 Run 目录。
          '';
          aor.agent.attention = lib.getExe attention;
          aor.agent.sessionReport = lib.getExe sessionReport;

          assertions = lib.mapAttrsToList (
            name: a:
            let
              how = config.aor.agent.launch.${a.harness}.account or { };
            in
            {
              assertion =
                config.aor.agent.launch ? ${a.harness}
                && (a.secret == null || how ? secretEnv)
                && (!a.login || how ? home);
              message = "账号 ${name}：harness ${a.harness} 没有启动说明，或者不支持这个账号的形态（见 trait/ai/harness/harness.nix 的 account）。";
            }
          ) config.aor.agent.accounts;
        }
        # 一次性搬迁：旧 Job 按登记的主机接收。GC root 的新路径先向 Nix 重新登记。
        {
          home.activation.agentStateMove = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
            run env INFRA_AGENT_STATE=${lib.escapeShellArg config.aor.agent.stateDir} \
              ${lib.optionalString (limits.sharedAccounts != null) "INFRA_AGENT_SHARED_ACCOUNTS=${lib.escapeShellArg limits.sharedAccounts}"} \
              PYTHONPATH=${package}/lib ${lib.getExe pkgs.python3} -m agentctl.migrate
          '';
        }
        # 让 Rex 在 server 重启后执行受管 Run 上报的恢复命令（见 agentctl/restore.py）。规则不带 flags：
        # 只信任这一条命令本身，编号之后不能再有别的参数。本机没有 Rex 时不需要。
        (lib.optionalAttrs (options.programs ? rex) {
          programs.rex.config = ''
            rex.set("resume.trust.infra", {
              command = { "infra", "agent", "resume", rex.match.name },
            })
          '';
        })
      ];
    };
}
