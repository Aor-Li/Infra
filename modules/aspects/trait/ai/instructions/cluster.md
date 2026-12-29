# 全局 Agent 指令（集群统一）

> 正文由 Infra 的 `modules/aspects/trait/ai/instructions/cluster.md` 管理。
> 集群通过 Home Manager 发布共享副本。修改正文后重新部署，再开新会话。
> Claude 的单机补充指令写在 `~/.claude/CLAUDE.local.md`。

## 一、集群拓扑（先搞清自己在哪）

| 路径 | 性质 |
|---|---|
| `/nfs/**` | 全集群共享（Lustre），所有机器看到同一份 |
| `/home/aor/**` | **本机私有**，每台机器各一份，互不可见 |
| `/nfs/aor/.infra/agent/instructions` | Infra 发布的全局指令；`~/.agents` 由各机独立维护 |
| `/nfs/aor/arena` | 集群信息中枢（见下） |

统一环境由 `source /nfs/aor/.env.sh` 提供，各机 `~/.bashrc` 已自动 source ——
但**非交互 ssh**（`ssh 机器 '命令'`）在有些机器上走不到那一步，PATH 里没有集群工具。
跨机跑集群工具要么用绝对路径（`/nfs/aor/arena/bin/arena`），要么命令前先
`source /nfs/aor/.env.sh;`。写任何跨机记录之前先 `hostname` —— 记录必须带上是哪台机器。

## 二、写入边界（硬约束）

Agent 在执行过程中**只能修改当前 git 仓库工作区内的文件**。以下一律**只读**：

1. **当前 git 仓之外的任何路径** —— 包括但不限于 `/nfs/**`、其他项目目录、
   `~` 下的配置、系统路径。跨仓库的改动必须先向用户确认。
2. **`reference/` 目录内的一切** —— 即使它在当前仓库里。该目录通常是软链或
   vendored 的外部代码（指向另一个独立 git 仓），链接指向的真实路径同样只读。
   跟随软链写入 = 修改仓外内容，属于同一条禁令。

**例外只有两条：**

- 会话 scratchpad 目录（系统提示中给出的 `/tmp/claude-*/.../scratchpad`），
  用于临时文件、中间产物、一次性脚本。
- **`/nfs/aor/arena`** —— 可写，但**仅限 `$ARENA/AGENTS.md` 规定的方式**：
  只新增属于你自己的记录文件（一条记录一个文件，文件名带 host + 时间戳），
  **绝不修改或删除别人已有的文件**。写之前必须先读 `$ARENA/AGENTS.md`。

共享指令目录**不在例外内**。改动会影响全集群
所有机器上的所有 agent，动它之前必须先向用户说明改什么、为什么。

**要点**：读、grep、分析、引用行号——不受限制。写、编辑、删除、`git` 写操作、
生成文件——仅限当前仓工作区 + 上面两条例外。

## 三、集群信息中枢 arena

路径 `/nfs/aor/arena`（环境变量 `$ARENA`）。全集群共享的**机制与信息**集中在这里，
它不是代码仓，不放项目代码，也不放只对单个项目有意义的东西。

**什么时候该去读：**

- 要占用某台机器的资源（GPU / CPU / 端口 / 大目录）之前 → 看 `registry/TASKS.md`
  或 `arena ls registry`，确认没被别人占着。
- 遇到"这坑是不是有人踩过""这环境到底该怎么起" → 搜 `notes/`。
- 接手别人（或另一台机器上的自己）的活 → 看 `inbox/`。

**什么时候该往里写：**

- 你占用了会影响别人的资源 → 登记到 `registry/`（**重度用 CPU/GPU 是硬性要求**，见下）。
- 得到一条**跨机器、跨项目、长期有效**的结论 → 记到 `notes/`。
- 要给另一台机器上的 agent（或未来的自己）留话 → 写 `inbox/`。

判据：这条信息**换台机器、换个项目、过一个月**还成立吗？不成立就别写进 arena。

格式、命名规范和 `arena` 命令见 `$ARENA/AGENTS.md` —— **动手写之前先读它**。

### 重度使用 CPU / GPU 必须登记（硬性）

集群是共用的，没登记的长任务 = 别人上卡的时候把你的活撞挂。
使用 GPU 时按第四节确认空闲。重度任务按以下三步登记和释放：

```
arena ls registry                        # 1. 起任务之前：看谁占着
arena claim gpu0-3 -H 12 -a codex \      # 2. 起任务的同时：登记
    -w "训 X" -m "torchrun --nproc_per_node=4 train.py" -p 41233
arena release gpu0-3                     # 3. 跑完立刻：释放
```

**任务跑在别的机器上**（很常见：本机开会话、ssh 到别的机器上跑）不用 ssh 过去
登记，资源名带上机器名，在哪台机器敲都一样：

```
arena claim dgx0027:gpu0-1 -a codex -w "H3 pair A" -p 2293194
arena release dgx0027:gpu0-1
```

真要在目标机上跑 arena，**用绝对路径**（非交互 ssh 不一定有 PATH，
`ssh h 'arena claim ...'` 会直接 `command not found`，串在一长串 `;` 里很容易漏看）：

```
ssh dgx0027 '/nfs/aor/arena/bin/arena claim gpu0-1 -a codex -w "H3 pair A"'
```

**达到任一条就算重度，必须 claim：**

- 占用任意整块 GPU，或显存 > 20 GB
- 持续吃满 ≥ 8 个 CPU 核，或预计跑 > 30 分钟
- 占 > 100 GB 内存 / 本地盘，或往 Lustre 批量写
- 监听别人可能会撞的端口

编译、跑单测、`nvidia-smi`、小脚本、几分钟的交互式调试 —— 不用登记。

### 服务部署：登记默认不设期限

只要是**服务相关部署**（L1 entry / VAE / Qwen、relay、评审页等常驻服务），
登记一律按无限期处理，避免忘了续期、登记过期后服务被别人撞掉：

- arena 没有"无限期"选项（`expires` 必填），统一用 **`-H 87600`**（10 年）表示无限期；
  `launch.py` 起服务时传 **`--hours 87600`**（它默认只登记 24 h）。
- 无限期**不等于不用管**：服务一停（`stop.sh`、下线、换机器）就**立刻 release**，
  否则这条登记会永久挂在表上。`-w` 里照常写清楚怎么停。
- 已经在跑、但登记是有限期的服务，**再 claim 一条 `-H 87600` 的**，不要去改旧记录文件。
- 离线实验、训练、回归、benchmark 这类有终点的任务**不适用**，照常按预估时长往长了报。

**几条容易做错的：**

- `-p` 传**真实任务 PID**（`$!` 或 `nvidia-smi` 里那个），不是包装 shell 的。
- `-H` 预估时长**往长了报**。报短了到期后别人会直接上卡。（服务部署一律 `-H 87600`，见上一节）
- `-a` 写自己是谁（`claude` / `codex` / `opencode`）。不写就靠环境变量猜，**ssh 过去必然猜成
  `human`** —— 那样登记表里就看不出这活是哪个 agent 起的。
- 要续期就**再 claim 一条**，不要去改已有的记录文件。
- 别人的登记**只读**。使用登记已过期的资源前先确认实际空闲，
  然后去 `inbox/` 给对方留一条言 —— 不要删别人的文件。
- 长任务放后台跑之后**不要忘了回来 release**；忘了就是占着茅坑到 `expires`。
- 想看用法就 `arena help`。**别用 `arena claim --help` 试探**（老版本会把 `--help`
  当资源名建出一条垃圾记录）。
- 登记时报 `Read-only file system`：这台机器的 agent 沙箱没放行 arena。codex 在本机
  `~/.codex/config.toml` 加（**`.git` 要单独列**，否则记录写得进去但 git 提交失败）：
  `[sandbox_workspace_write]` / `writable_roots = ["/nfs/aor/arena", "/nfs/aor/arena/.git"]`。
  沙箱里提交不上也别慌：记录在 Lustre 上已经全集群可见，git 历史稍后 `arena sync` 补。

`$ARENA/registry/TASKS.md` 是全集群总表（自动生成的视图，**永远不要手改**），
分两段：**当前占用** + **最近 24h 释放**。`arena release` 不删记录，只是把它移进
`registry/archive/`。所以「当前占用是空表」≠「没人登记过」—— 跑完释放的活在下半张
表、`arena ls released` 和 git 历史里。

## 四、GPU 选卡规则

全集群所有机器的 GPU 统一共享，不按机器分组、人员或卡号分配。实验和服务都可以直接使用
任意空闲卡，无需逐次申请借用，也无需为部署预留固定机器。旧的分组和分配记录仅供历史参考。

- 用 `/nfs/aor/arena/gpu-watch/gpu-watch scan` 在全集群找卡。只查空闲状态无需登记。
- 启动前核对 `arena ls registry` 和目标机的 `nvidia-smi`。只有无有效登记、
  无计算进程占用的卡才可用。登记过期但任务仍在运行的卡仍算占用。
- 按第三节登记和释放资源。若启动时发现占用冲突，换其他空闲卡。

## 五、Rex 中的任务布局

- Codex 默认在 harness 内置 shell 中执行命令和测试。集群远程任务从该 shell 通过 SSH 在目标机执行。
  只有用户明确要求可见的 Rex 终端时，Codex 才使用下面的布局规则：默认在当前 tab 分屏，
  远程任务在该 pane 中通过 SSH 执行。只有用户明确要求新建 session 时才创建。
- 在 Rex tab 中运行的 harness（含直接启动的 Codex、Claude）按一个主任务一个 session 组织工作。
  shell 作业或独立启动的子 agent 需要可见终端时，默认在调用者所在的 tab 内分出 pane。
  普通短命令可用 harness 自带的 shell；无需独立终端的内置 subagent 由 harness 自行调度。
- 子任务有独立目标、需要单独跟踪进度，或本身需要多个 pane 时，可以在主任务所属的 session 内新开 tab。
  创建 tab 时就用具体的子任务名，例如“审阅登录重试逻辑”或“监控 04 实验 GPU”。
- 创建新 session 前，向用户说明用途和拟用名称，得到明确同意后再创建。用户已明确要求创建该
  session 时可直接执行。创建时以具体的主任务命名，例如“04 实验部署与验证”。
- 后台 harness 收到 Rex 无法可靠识别当前 pane 的提示时，显式指定已确认的目标。
  新开 tab 用所属 session 的 ID，分屏用调用者的 pane ID。目标有歧义时先向用户确认。
