# Claude Code hook：把 subagent、后台 Bash 与 Monitor 作为子记录，用 OSC 7501（Program Status
# Protocol）报给终端。Claude Code 自己只报根记录，主对话这一轮一结束就是 done，
# 后台还在跑的东西终端看不到；子记录与根记录并存，Rex 据此继续转圈。
#
#   claude-program-status hook               由 hook 调用，stdin 是 hook 的 JSON 输入
#   claude-program-status watch TTY PID ID [TIMEOUT_MS] [SESSION]
#                                            后台任务的监视进程，由 hook 自己拉起
#
# 记录 id：agent/<agent_id>（subagent）、bg/<task_id>（后台 Bash / Monitor）。
# 协议：https://www.superlogical.com/rex/docs/build/program-status

app="claude-code"

# OSC 7501 报告。$1 tty，$2 状态，$3 id，$4 title，$5 msg（后两者为纯文本，可为空）
report() {
  local tty=$1 state=$2 id=$3 title=${4:-} msg=${5:-} body
  body="state=$state:id=$id"
  if [[ $state != clear ]]; then
    body+=":app=$app"
    [[ -n $title ]] && body+=":title=$(printf '%s' "$title" | base64 -w0)"
    [[ -n $msg ]] && body+=":msg=$(printf '%s' "$msg" | base64 -w0)"
  fi
  # shellcheck disable=SC1003 # 结尾是 ST（ESC \），不是转义单引号
  printf '\e]7501;%s\e\\' "$body" >"$tty" 2>/dev/null || true
}

# id 段只允许 [A-Za-z0-9_.+-]{1,32}，否则整条报告被丢弃
segment() {
  local s
  s=$(printf '%s' "$1" | tr -c 'A-Za-z0-9_.+-' '_')
  printf '%s' "${s:0:32}"
}

# hook 进程没有终端：沿进程链往上找第一个有 tty 的祖先，即 Claude Code 本体。
# 输出 "PID /dev/pts/N"；找不到（非交互运行）则失败。
find_claude() {
  local pid=$PPID tty ppid
  while [[ $pid -gt 1 ]]; do
    read -r ppid tty < <(ps -o ppid=,tty= -p "$pid") || return 1
    if [[ -n $tty && $tty != "?" ]]; then
      printf '%s /dev/%s\n' "$pid" "$tty"
      return 0
    fi
    pid=$ppid
  done
  return 1
}

# 后台 Bash 与 Monitor 的输出文件结束时以 "[exited with code N]" 收尾，被 TaskStop 杀掉时以
# "[killed]" 收尾；看到任一个就清掉记录。
# Monitor 带超时（timeoutMs），到期被杀时不一定留下这一行，所以过了期限也清掉。
# Claude Code 退出时终端会自己丢弃 working 记录，监视进程跟着退出，不再写 tty。
#
# 输出文件在 <root>/<项目目录名>/<session>/tasks/<task>.output。Monitor 的文件要等第一条事件才
# 创建，可能一等十几分钟，所以这里只用通配符定位、不遍历：root 是所有会话共用的临时目录，
# 遍历它又慢，又会在别的会话删文件时失败。脚本开着 errexit，循环里任何一步失败都会让监视进程
# 不发 clear 就退出、记录永远留在终端上，所以每一步都不能返回非 0。
watch_task() {
  local tty=$1 claude=$2 task=$3 timeout_ms=${4:-} session=${5:-} file="" root last deadline="" candidate
  root="${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/claude-$(id -u)"
  [[ $timeout_ms =~ ^[0-9]+$ ]] && deadline=$((SECONDS + timeout_ms / 1000 + 30))
  while kill -0 "$claude" 2>/dev/null; do
    if [[ -n $deadline ]] && ((SECONDS > deadline)); then
      report "$tty" clear "bg/$(segment "$task")"
      return 0
    fi
    if [[ -z $file ]]; then
      # 没匹配上时通配符原样留下，-f 判断为假
      for candidate in "$root"/*/"${session:-*}/tasks/$task.output"; do
        if [[ -f $candidate ]]; then
          file=$candidate
          break
        fi
      done
    fi
    if [[ -n $file ]]; then
      last=$(tail -n 1 "$file" 2>/dev/null) || last=""
      if [[ $last =~ ^\[(exited\ with\ code\ [0-9]+|killed)\]$ ]]; then
        report "$tty" clear "bg/$(segment "$task")"
        return 0
      fi
    fi
    sleep 2
  done
}

# subagent 被 API 错误（额度用完等）终止时不一定有 SubagentStop，记录会一直是 working。
# 主对话每轮结束时对照 subagent 的 transcript 补清：最后一条消息是 assistant 且不是在等工具结果
# （stop_reason 既非空也非 tool_use），这个 subagent 就已经结束。清一条不存在的记录没有副作用，
# 所以不记状态，把最近一天动过的 transcript 都过一遍。
sweep_agents() {
  local tty=$1 input=$2 transcript session dir file id finished
  transcript=$(jq -r '.transcript_path // empty' <<<"$input")
  session=$(jq -r '.session_id // empty' <<<"$input")
  [[ -n $transcript && -n $session ]] || return 0
  dir="$(dirname "$transcript")/$session/subagents"
  [[ -d $dir ]] || return 0
  while IFS= read -r file; do
    # 末尾一行可能正写到一半，jq 解析失败就当它还在跑
    finished=$(tail -n 50 "$file" 2>/dev/null | jq -rs '
      [.[] | select(.type == "assistant" or .type == "user")] | last
      | .type == "assistant" and (.message.stop_reason // "tool_use") != "tool_use"' 2>/dev/null) || finished=""
    if [[ $finished == true ]]; then
      id=$(basename "$file" .jsonl)
      report "$tty" clear "agent/$(segment "${id#agent-}")"
    fi
  done < <(find "$dir" -maxdepth 1 -name 'agent-*.jsonl' -mmin -1440 2>/dev/null || true)
}

handle_hook() {
  local input event claude_pid tty id
  input=$(cat)
  read -r claude_pid tty < <(find_claude) || return 0
  event=$(jq -r '.hook_event_name // empty' <<<"$input")

  case $event in
  Stop | StopFailure)
    sweep_agents "$tty" "$input"
    ;;
  SubagentStart)
    id="agent/$(segment "$(jq -r '.agent_id // empty' <<<"$input")")"
    report "$tty" working "$id" "$(jq -r '.agent_type // "subagent"' <<<"$input")"
    ;;
  SubagentStop)
    id="agent/$(segment "$(jq -r '.agent_id // empty' <<<"$input")")"
    report "$tty" clear "$id"
    ;;
  PostToolUse)
    local tool
    tool=$(jq -r '.tool_name // empty' <<<"$input")
    case $tool in
    Bash | Monitor)
      local task msg title=background timeout=""
      if [[ $tool == Bash ]]; then
        task=$(jq -r '.tool_response.backgroundTaskId // empty' <<<"$input")
      else
        # persistent 的 Monitor 没有期限，交给 "[exited …]" 或 TaskStop 清
        title=monitor
        task=$(jq -r '.tool_response.taskId // empty' <<<"$input")
        timeout=$(jq -r 'if .tool_response.persistent then empty else (.tool_response.timeoutMs // empty) end' <<<"$input")
      fi
      [[ -n $task ]] || return 0
      # msg 必须是单行、不含控制字符
      msg=$(jq -r '(.tool_input.description // .tool_input.command // "")
                   | explode | map(if . < 32 or (. >= 127 and . < 160) then 32 else . end)
                   | implode | .[0:160]' <<<"$input")
      report "$tty" working "bg/$(segment "$task")" "$title" "$msg"
      setsid "$0" watch "$tty" "$claude_pid" "$task" "$timeout" \
        "$(jq -r '.session_id // empty' <<<"$input")" </dev/null >/dev/null 2>&1 &
      ;;
    TaskStop | KillShell)
      local task
      task=$(jq -r '.tool_input.task_id // .tool_input.shell_id // empty' <<<"$input")
      if [[ -n $task ]]; then report "$tty" clear "bg/$(segment "$task")"; fi
      ;;
    esac
    ;;
  esac
}

case ${1:-} in
hook) handle_hook ;;
watch) watch_task "$2" "$3" "$4" "${5:-}" "${6:-}" ;;
*)
  echo "usage: claude-program-status hook | watch TTY PID TASK [TIMEOUT_MS] [SESSION]" >&2
  exit 2
  ;;
esac
