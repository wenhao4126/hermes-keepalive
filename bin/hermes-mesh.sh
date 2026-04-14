#!/usr/bin/env bash
set -euo pipefail

SESSION_NAME="${HERMES_SESSION_NAME:-hermes-mesh}"
WORKDIR="${HERMES_WORKDIR:-$PWD}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
QUEUE_FILE="${HERMES_QUEUE_FILE:-$WORKDIR/todo.hermes.md}"
TEMPLATE_FILE="${HERMES_TEMPLATE_FILE:-$SCRIPT_DIR/hermes-todo-template.md}"
MONITOR_SCRIPT="${HERMES_MONITOR_SCRIPT:-$SCRIPT_DIR/hermes-monitor.sh}"
AUDIT_FIFO="${HERMES_AUDIT_FIFO:-/tmp/${SESSION_NAME}.audit}"

usage() {
  cat <<USAGE
Usage:
  hmesh                         # 启动/附加 mesh 会话
  hmesh audit-start [target]    # 开始审计（默认 target: ${SESSION_NAME}:orchestrator.0）
  hmesh audit-stop [target]     # 停止审计
  hmesh audit-status [target]   # 查看目标 pane 是否在审计

Target format examples:
  ${SESSION_NAME}:orchestrator.0
  ${SESSION_NAME}:worker-code.0
USAGE
}

to_abs_path() {
  local p="$1"
  if command -v realpath >/dev/null 2>&1; then
    realpath -m -- "$p"
  elif command -v readlink >/dev/null 2>&1; then
    readlink -f -- "$p" 2>/dev/null || printf '%s\n' "$p"
  else
    printf '%s\n' "$p"
  fi
}

pane_target() {
  local target="${1:-${SESSION_NAME}:orchestrator.0}"
  if [[ "$target" != *:* ]]; then
    target="${SESSION_NAME}:${target}"
  fi
  printf '%s\n' "$target"
}

ensure_session_exists() {
  if ! tmux has-session -t "${SESSION_NAME}" 2>/dev/null; then
    echo "No tmux session named '${SESSION_NAME}'. Run hmesh first."
    exit 1
  fi
}

ensure_target_exists() {
  local target="$1"
  if ! tmux list-panes -a -F '#{session_name}:#{window_name}.#{pane_index}' | rg -x "${target}" >/dev/null 2>&1; then
    echo "Pane target not found: ${target}"
    echo "Available panes in ${SESSION_NAME}:"
    tmux list-panes -t "${SESSION_NAME}" -a -F '  #{session_name}:#{window_name}.#{pane_index} (#{pane_current_command})'
    exit 1
  fi
}

audit_start() {
  local target
  target="$(pane_target "${1:-}")"
  ensure_session_exists
  ensure_target_exists "$target"

  mkfifo -m 600 "$AUDIT_FIFO" 2>/dev/null || true
  local pipe_cmd
  printf -v pipe_cmd 'cat >> %q' "$AUDIT_FIFO"
  tmux pipe-pane -t "$target" -o "$pipe_cmd"

  echo "审计已开始: target=${target}"
  echo "审计流文件: ${AUDIT_FIFO}"
  echo "查看方式: less +F ${AUDIT_FIFO}"
}

audit_stop() {
  local target
  target="$(pane_target "${1:-}")"
  ensure_session_exists
  ensure_target_exists "$target"

  tmux pipe-pane -t "$target"
  rm -f "$AUDIT_FIFO"
  echo "审计已停止: target=${target}"
}

audit_status() {
  local target
  target="$(pane_target "${1:-}")"
  ensure_session_exists
  ensure_target_exists "$target"

  local pipe
  pipe="$(tmux display-message -p -t "$target" '#{pane_pipe}' 2>/dev/null || true)"
  if [[ -n "$pipe" ]]; then
    echo "审计状态: ON"
    echo "target: ${target}"
    echo "pane_pipe: ${pipe}"
    echo "audit_file: ${AUDIT_FIFO}"
  else
    echo "审计状态: OFF"
    echo "target: ${target}"
  fi
}

WORKDIR="$(to_abs_path "${WORKDIR}")"
QUEUE_FILE="$(to_abs_path "${QUEUE_FILE}")"
TEMPLATE_FILE="$(to_abs_path "${TEMPLATE_FILE}")"
MONITOR_SCRIPT="$(to_abs_path "${MONITOR_SCRIPT}")"

ORCHESTRATOR_PROMPT="${HERMES_ORCHESTRATOR_PROMPT:-You are the orchestrator. Enforce max 3 parallel roles: orchestrator + worker-code + worker-verify. Pull tasks from ${QUEUE_FILE}, assign one task per worker, and run a barrier check before merge.}"
WORKER_CODE_PROMPT="${HERMES_WORKER_CODE_PROMPT:-You are worker-code. Execute only one coding task at a time from ${QUEUE_FILE}. Update task status and hand off for verification when done.}"
WORKER_VERIFY_PROMPT="${HERMES_WORKER_VERIFY_PROMPT:-You are worker-verify. Execute tests/review for one task at a time from ${QUEUE_FILE}. Record pass/fail and blockers in the barrier checklist.}"

ensure_queue_file() {
  if [[ -f "${QUEUE_FILE}" ]]; then
    return 0
  fi
  if [[ -f "${TEMPLATE_FILE}" ]]; then
    cp "${TEMPLATE_FILE}" "${QUEUE_FILE}"
  else
    cat > "${QUEUE_FILE}" <<'TEMPLATE_EOF'
# Hermes Task Queue
## Backlog
- [ ] task-001:

## In Progress (max 3 roles)
- [ ] orchestrator:
- [ ] worker-code:
- [ ] worker-verify:

## Done
- [ ] 

## Barrier Checklist
- [ ] All active tasks have result notes
- [ ] Tests executed and outcomes recorded
- [ ] Regressions checked
- [ ] Merge decision: go / no-go
TEMPLATE_EOF
  fi
}

attach_existing_session() {
  ensure_queue_file
  ensure_window "orchestrator" "${ORCHESTRATOR_PROMPT}"
  ensure_window "worker-code" "${WORKER_CODE_PROMPT}"
  ensure_window "worker-verify" "${WORKER_VERIFY_PROMPT}"
  ensure_monitor_window
  tmux select-window -t "${SESSION_NAME}:orchestrator"
  tmux attach -t "${SESSION_NAME}"
  exit 0
}

start_window() {
  local window="$1"
  local prompt="$2"
  local target="${SESSION_NAME}:${window}"

  tmux send-keys -t "${target}" "cd \"${WORKDIR}\" && hermes" C-m
  sleep 1
  tmux send-keys -t "${target}" "${prompt}" C-m
}

ensure_window() {
  local window="$1"
  local prompt="$2"
  if ! tmux list-windows -t "${SESSION_NAME}" -F '#{window_name}' | rg -x "${window}" >/dev/null 2>&1; then
    tmux new-window -t "${SESSION_NAME}" -n "${window}"
    start_window "${window}" "${prompt}"
  fi
}

ensure_monitor_window() {
  if ! tmux list-windows -t "${SESSION_NAME}" -F '#{window_name}' | rg -x "monitor" >/dev/null 2>&1; then
    tmux new-window -t "${SESSION_NAME}" -n monitor
    tmux send-keys -t "${SESSION_NAME}:monitor" "cd \"${WORKDIR}\" && HERMES_SESSION_NAME=\"${SESSION_NAME}\" \"${MONITOR_SCRIPT}\"" C-m
    return 0
  fi

  local cmd
  cmd="$(tmux display-message -p -t "${SESSION_NAME}:monitor.0" '#{pane_current_command}' 2>/dev/null || true)"
  if [[ "${cmd}" == "htop" || "${cmd}" == "btm" ]]; then
    tmux send-keys -t "${SESSION_NAME}:monitor.0" C-c
    tmux send-keys -t "${SESSION_NAME}:monitor.0" "cd \"${WORKDIR}\" && HERMES_SESSION_NAME=\"${SESSION_NAME}\" \"${MONITOR_SCRIPT}\"" C-m
  fi
}

case "${1:-}" in
  audit-start)
    shift
    audit_start "${1:-}"
    exit 0
    ;;
  audit-stop)
    shift
    audit_stop "${1:-}"
    exit 0
    ;;
  audit-status)
    shift
    audit_status "${1:-}"
    exit 0
    ;;
  -h|--help|help)
    usage
    exit 0
    ;;
esac

if tmux has-session -t "${SESSION_NAME}" 2>/dev/null; then
  attach_existing_session
fi

ensure_queue_file
tmux new-session -d -s "${SESSION_NAME}" -n orchestrator
tmux new-window -t "${SESSION_NAME}" -n worker-code
tmux new-window -t "${SESSION_NAME}" -n worker-verify
tmux new-window -t "${SESSION_NAME}" -n monitor

start_window "orchestrator" "${ORCHESTRATOR_PROMPT}"
start_window "worker-code" "${WORKER_CODE_PROMPT}"
start_window "worker-verify" "${WORKER_VERIFY_PROMPT}"
tmux send-keys -t "${SESSION_NAME}:monitor" "cd \"${WORKDIR}\" && HERMES_SESSION_NAME=\"${SESSION_NAME}\" \"${MONITOR_SCRIPT}\"" C-m

tmux select-window -t "${SESSION_NAME}:orchestrator"
tmux attach -t "${SESSION_NAME}"
