# 提供：受管 Run——`infra agent` 背后的程序 agentctl 与运行协议。
#
# 保留原生 `claude`、`codex` 入口，另外提供 `infra agent`。计划、分工和结果处理由 Main Run 里的模型决定；
# 程序只负责启动、记录、互斥和回收。框架只补上 harness 原生做不到的四件事：跨 harness 的 Role、与开发环境
# 组合、独立于对话的记录、在 Rex 里可见可接管的委派。Role 的共同上下文与日常定制的边界见 ../role/role.nix。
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
# 能委派的因此一定是写的 Run，子 Run 的读写级别不会超过父 Run。
# 运行协议分两段。向下的正文在本 aspect，和各 harness 自己的等待方式一起接在有委派权的 Role 说明后。
# 向上的回报规则由 spawn 放进初始输入，和 Root、Workdir、本 Run 的目录、票据一起送达。
# Main Run 向用户交付，Delegated Run 用 report 回报。--bare 只选择账号，在当前目录 exec 原生程序；不登记 Job。用同一账号传入 -- resume（Claude 用 -- --resume）可接回原生历史。
# r1 是 Main Run 的目录，具有与 Delegated Run 相同的材料位置；它没有轮次、没有占用登记，不计入存活数量。
#
# ── 互斥与工作区 ──────────────────────────────────────────────────────────────────────────────
#
# 同一父 Run 的子树之间互斥：同时可以有若干读分支或一个写分支。占用登记放
# 本代的 meta 目录，同一 Root 的同代 Job 共用。running、blocked、interrupted 持有，其余释放。
# 并行开发用各自的 worktree，每个是一个 Root；程序不创建 worktree。
#
# 带委派权的 Run 在其子 Run 持有占用登记期间只写自己的 Run 目录，靠向下运行协议约束。
# 一个 Root 最多一个执行中的写 Job，见 agentctl/records.py。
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
# 凭据只保存引用，不写进 store、记录或日志。
# 记录放 <Root>/.infra-agent/，分两类：meta 是程序会读回来做判断的控制状态，只在同一个协议编号内有效；
# 任务材料（spec、证据、回报正文）程序从不解析。协议不兼容时由用户 `infra agent reset` 换代：整代 meta
# 丢弃，任务材料原样保留，之后新开 Job 接续。Job 归属于启动它的主机，别的主机只能查看。
#
# ── 细则（写在 agentctl/ 各模块的开头）────────────────────────────────────────────────────────
#
#   records.py     meta 与任务材料的划分和目录布局；写 Job 的名额、pause / unpause、只读 Job 的重叠标注
#   generation.py  换代：协议编号、不兼容与失效、代号、重置、接续、第一次部署
#   roots.py       Root 的取法；Root 之间按目录禁止嵌套，以及为此设的登记处
#   jobs.py        状态目录的两层布局、Job 编号、归属主机、GC root
#   runs.py        委派树：互斥、激活、指令、show、回报、回收、attention、环境、恢复、布局；结构化回报
#   guards.py      护栏
#   repos.py       各仓的 HEAD 对比、干净检查、审阅过期
#   accounts.py    账号条目
#   launch.py      按 harness 表拼启动命令、激活开发环境
#   restore.py     Rex 重启后的恢复；rex.py 是与 Rex 的全部交互
#   cli.py         各动作的规则（入口与调用者分组见 trait/cli/agent/agent.nix）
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
# （名字取 --label 指定的子任务名，省略时取票据首行前 24 个字符，不抢焦点，进程退出后保留）；Run 记录保存 block 编号。不在 Rex 里时 run 可用，
# spawn 失败并说明。用户手动关掉标签页 → exited。关掉 Main Run 的 pane 不影响 Delegated Run。
# Rex 承载受管 Run 的交互 pane。临时参与实验、只在共享盘交换数据与结果的节点无需常驻 Rex。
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
# ── 否掉的做法 ────────────────────────────────────────────────────────────────────────────────
#
# 只列以后还可能被重新提出的；每个 Role 一个独立配置目录见 ../role/role.nix。
#
#   - 在 Claude agent teams 或 `claude --bg` 之上构建：不用自己管进程和回收。但它们只属于一种 harness，
#     执行过程对用户不可见，也没有独立于对话的记录。
#   - 命令行按次调整委派权（`run --delegates`，或让 `--bare` 按次打开委派）：委派权一旦脱离 Role，运行协议
#     就得按 Job 注入，harness 表里每个 Role 要多一份变体。要别的组合就定义一个 Role。
#   - Role 之间的继承（`extends`）：运行协议已按委派权和 spawn 自动送达，剩下的共享文字用 Nix 的值。
#   - 写权随委派转移（父 Run 把占用登记借给写的子 Run）：要多出借出、收回两种状态转移，而登记本来就拦不住
#     进程写文件。
#   - Job 之间不互斥，或只让各 Job 的第一层委派在 Root 范围互斥：两个 Job 能同时写，回报里的 HEAD 对比混进
#     对方的提交，而这是程序唯一能替模型作证的东西；Main Run 自己的提交也归不到 Job 头上。
#   - 按进程是否活着判断 Job 在不在执行（退出对话就是暂停）：别的主机上的进程判断不了，用户也希望暂停时
#     对话留在 pane 里。
#   - `pause` 不要求工作区干净：带着未提交的修改换手，「这段时间的 HEAD 变化属于这个 Job」就不成立了。
#   - 暂停期间把需要占用的子 Run 接回来、只是不给占用登记：会多出一种进程活着、没有占用、这一轮也没结束
#     的状态。
#   - 所有写的 Role 回报时都拿 Root 的锁：锁是给有孩子的 Run 用的，没有委派权的写 Role 不需要，在 Codex 的
#     沙箱里还可能拿不到。
#   - Job 按启动时的版本做完（switch 不打断进行中的 Job）：新程序要能把命令转交给旧程序，于是要有不随版本
#     变化的入口、跨版本的准入锁和摘要；归属主机离线时还得由不认识旧格式的程序废弃旧占用。每补一处都在
#     冻结更多跨版本的格式。
#   - 重置时逐个列出将失效的 Job：新程序读不懂旧代的 meta，要列就得再冻结一份跨协议的 Job 清单。
#   - 换代之后沿用原 Job 编号：旧代的晚到动作（叶子的回报、Rex 的恢复、容器的清理）会命中新执行的对象。
#   - 版本标识取构建哈希或 catalog 的 store 路径：改一句提示词也会要求重置；catalog 里有账号和启动器，
#     不同主机本来就不同。
#   - 嵌套按 git 关系判定，只拒绝 submodule：harness 的沙箱按目录放开，外层的写 Job 物理上写得到内层。
#   - 为共享盘专门设计跨主机的登记处，或把状态目录拆成共享和本机两个根：都是只为集群存在的机制或约定。
#     程序只保证状态目录可以被共享，整个 `~/.infra` 软链到共享盘即可。
#   - 深层 Run 的权限确认逐层上报：每一层都要醒来转述，`blocked` 还会结束中间层的这一轮。
#   - worktree 与 Job 分开登记，互斥的单位从 Root 改成工作区：名额、占用登记、干净检查和 HEAD 对比都建立在
#     「一个 Root 就是一个工作区」之上，要逐条改挂；bare 布局的 worktree 又不在 `.infra-agent/` 下，仍是两套。
#
# ── 代价 ──────────────────────────────────────────────────────────────────────────────────────
#
# 正文各节没有说到的后果。叠加不等于隔离见 ../role/role.nix。
#
#   - 互斥和委派限制是防误操作，不是安全边界：占用登记是文件内容，不阻止任何进程读写文件；Main Run 自己的
#     写入只受运行协议约束。
#   - 只读的 Role 不能委派，以后的流程 Role 若要并行委派只读的审阅，它自己就必须有写权限。
#   - 忘了 `pause` 或 `stop` 的 Job 会挡住同一个 Root 的下一次 `run`，归属主机离线时只能整代重置。
#   - 每次带 Role 的 `run` 都在 Root 下留一个记录目录。
#   - 没有在当前对话里原地开始流程的入口：要么一开始就用流程 Role 启动，要么由 Main Run 委派出去，上下文
#     靠票据传递。
#
# ── 之后与待办（做完删掉对应的行）─────────────────────────────────────────────────────────────
#
# TODO: fix、study、watch 这几个流程 Role：内容和方向等用户定；watch 还需要可靠的事件唤醒。
# TODO: attention 直接通知用户的渠道（桌面通知或 Rex 提示），不依赖 Main Run 正在 wait。
# TODO: 原地换 Role（同一段对话重启后换成流程 Role）：要先实测换掉系统提示之后的行为。
# TODO: 逐个验证并修复各 harness 环境的委派能力，cc-claude 优先（现在它的 Delegated Run 不能委派，
#       也不能当 Main Run，原因见 ../account/cc-claude.nix）。
# TODO: spawn 的分屏：要改成按 pane 开和关，并验证关闭、强制清理、重启接回都只作用于目标 pane
#       （agentctl/rex.py 和 runs.py 的 TODO）。
# TODO: 替用户建 worktree 的显式入口（2026-12-15 定为要做）：例如 `run --worktree <分支>`，程序建 worktree
#       再以它为 Root 启动 Job；不带参数时行为不变，Root 的定义不动。要定的：worktree 放哪（不能在已有的
#       Root 之内）、谁清理、bare 布局与一般的仓各怎么放。
# NOTE: 项目范围暂不建（2026-12-15 定）：Root 之上、同一个代码仓的各个工作区共用的那一层，定义为 git
#       公共目录（`git rev-parse --git-common-dir`）对应的项目，bare 布局和一般的仓加手动 worktree 因此是
#       同一个定义。Root 仍然是工作区，Root 的规则不变。暂不建的原因：现在记在 Root 上的内容（占用登记、
#       名额、锁、代号、干净检查、HEAD 对比、Job 记录）都只属于一个工作区，Job 编号和 Root 索引已经在本机
#       状态目录；分支之间的依赖是 git 自己的事实，跨 Root 的 Job 协调是另一项功能。等有使用者时再定存放
#       位置，届时要满足：不叫 .infra-agent（嵌套检查靠这个名字向上找）；它在所有 Root 之外，各 harness 的
#       沙箱要单独放行这一个目录，不能放开整个顶层（兄弟工作区都在里面）；只放只追加、写完不改的内容，
#       可变的共享状态会成为跨版本必须稳定的约定，还要多一把锁。
# TODO: ~/.local/share/infra-env/ 要不要搬到 ~/.infra/env/：搬的话每个已绑定的代码仓都要重新绑定，
#       等用户决定（trait/env/runtime/devenv.nix 开头）。
# TODO: bare 布局的仓怎么用 Env：现在的 `infra env bind` 是按一般的仓设计的，开发环境、配置和缓存跟代码
#       版本有关，不能直接在 worktree 之间共用（绑定属于项目，缓存属于工作区）。等有 bare 布局的仓需要
#       Env 时再分析，和下一条一起定。
# TODO: worktree 删除后 Job 记录丢失：.infra-agent/ 经 info/exclude 忽略，`git worktree remove` 不报错，
#       连同里面的 spec、issues、证据一起删掉（git 2.56.1 实测），本机登记里留下指向不存在目录的 Job。
#       bare 布局的 worktree 合并后就删，一般的仓手动加的 worktree 也一样，只有主工作区没有这个问题。
#       候选做法三个，未定：stop 之后把记录归档到项目范围（它是项目范围的第一个候选使用者）；stop 之后由
#       用户导出到指定目录，本机登记记下导出路径；Job 存活期间用 `git worktree lock --reason` 挡住误删
#       （只防误删，不代替归档，不动用户自己加的锁）。
# TODO: Infra 自己的 worktree 建在主工作区之内（Claude Code 的 .claude/worktrees/），按目录禁止嵌套，它们和
#       主工作区不能都跑带 Role 的 Job（.infra-agent/ 在 stop 之后也留着）。要不要换 bare 布局、或把
#       worktree 建到仓外，等用户决定。
# TODO: 各机器都 switch 过之后删掉下面的一次性搬迁 agentStateMove。
# TODO: 容器的 container.sh 若肯多透传 INFRA_AGENT_JOB / RUN / ROOT，cc-claude 的启动器就不必照抄它的命令。
# TODO: 补真实场景的验证：因 API 错误停下（StopFailure）的 attention 只直接调用过 hook 程序；容器账号的
#       启动器退出时清掉容器里的进程（../account/cc-claude.nix）只单独验过清理逻辑。
# NOTE: Rex 重启接回后要等 Claude 的输入界面就绪再 send：过早的 send 会把消息留在输入框，要再按一次回车。
#
# ── 验收 ──────────────────────────────────────────────────────────────────────────────────────
#
# 验收分三层，越往后越贵、跑得越少：
#   1. 标准库 unittest，放 agentctl/tests/，用假的 harness 条目和放在 PATH 最前面的假 rex 脚本；同时挂成
#      flake 的 checks.<system>.agentctl 单独构建。
#   2. 构建 home 的 activationPackage 但不激活，用产物里的 `infra agent` 在临时 git 仓里跑；Rex 是真的，
#      harness 仍是假的。
#   3. 真的 Claude 加临时 Root，不碰真实项目。每批开跑前先列出要跑的项目和大约起几个会话，用户同意后才跑。
# switch 只由用户执行。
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
          env = {
            ${how.home.env} = "{home}";
          }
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
            - 一个主任务使用一个 Rex session。子任务用 `infra agent spawn --role <Role> --label "<子任务名>" "<票据>"`，
              在同一 session 下打开以子任务名命名的新 tab。票据要自足，写明范围、交付物、项目路径与证据；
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
              ${
                lib.optionalString (
                  limits.sharedAccounts != null
                ) "INFRA_AGENT_SHARED_ACCOUNTS=${lib.escapeShellArg limits.sharedAccounts}"
              } \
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
