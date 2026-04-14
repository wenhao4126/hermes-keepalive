#!/usr/bin/env bash
# ============================================================
# Hermes Keep-Alive Cron Wrapper
#
# 功能：
#   1. 使用 flock 防止多个 cron job 同时操作同一资源
#   2. 检查 LOOP-STATE.md 决定是否执行
#   3. 结构化日志输出
#
# 使用：
#   hermes-keepalive-cron.sh <job_name> <action>
#
# Job names: watchdog, replayer, escalator, validator, smoke-test
# Actions: run, status, check-loop-state
#
# ============================================================

set -euo pipefail

JOB_NAME="${1:-unknown}"
ACTION="${2:-run}"
VAULT="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/Obsidian Vault}"
LOCK_DIR="/tmp/hermes-locks"
LOG_DIR="/tmp/hermes-watchdog"

mkdir -p "$LOCK_DIR" "$LOG_DIR"

# flock 超时 (秒)
FLOCK_TIMEOUT="${HERMES_FLOCK_TIMEOUT:-30}"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# 结构化日志
structured_log() {
    local level="$1"
    local msg="$2"
    local ts=$(date -Iseconds)
    local json="{\"timestamp\":\"$ts\",\"job\":\"$JOB_NAME\",\"level\":\"$level\",\"message\":\"$msg\"}"

    # 写入 JSON 日志文件
    echo "$json" >> "$LOG_DIR/cron-structured.log"

    # 也写入普通日志
    echo "[$ts] [$JOB_NAME] [$level] $msg" >> "$LOG_DIR/cron.log"

    # 控制台输出（非 daemon 时）
    case $level in
        INFO)  echo -e "${CYAN}[$JOB_NAME] $msg${NC}" ;;
        WARN)  echo -e "${YELLOW}[$JOB_NAME] ⚠ $msg${NC}" ;;
        ERROR) echo -e "${RED}[$JOB_NAME] ✗ $msg${NC}" ;;
        OK)    echo -e "${GREEN}[$JOB_NAME] ✓ $msg${NC}" ;;
    esac
}

# 检查 Loop State
check_loop_state() {
    local loop_state_file="$VAULT/Tasks/Session-Resume-Workflow/LOOP-STATE.md"

    if [ ! -f "$loop_state_file" ]; then
        structured_log WARN "LOOP-STATE.md not found, skipping job"
        return 1
    fi

    local state=$(grep "state:" "$loop_state_file" | head -1 | cut -d: -f2 | tr -d ' ')

    if [ "$state" != "armed" ]; then
        structured_log INFO "Loop state is '$state' (not armed), skipping job"
        return 1
    fi

    structured_log OK "Loop state is armed, proceeding with job"
    return 0
}

# 使用 flock 执行任务
run_with_lock() {
    local lock_file="$LOCK_DIR/$JOB_NAME.lock"

    structured_log INFO "Acquiring lock for $JOB_NAME..."

    # flock: -w 等待超时, -n 不等待直接失败, -x 独占锁
    if ! flock -w "$FLOCK_TIMEOUT" 200; then
        structured_log WARN "Failed to acquire lock for $JOB_NAME (timeout after $FLOCK_TIMEOUTs)"
        structured_log WARN "Another instance may be running, skipping this run"
        return 1
    fi

    structured_log OK "Lock acquired for $JOB_NAME"

    # 执行实际任务
    case $JOB_NAME in
        watchdog)
            ~/.hermes/bin/hermes-watchdog.sh --daemon 2>&1 || true
            ;;
        replayer)
            # 检查是否有停滞任务并执行一个步骤
            for stale_file in "$LOG_DIR/win_*_stale.txt"; do
                if [ -f "$stale_file" ]; then
                    local count=$(cat "$stale_file")
                    if [ "$count" -ge 15 ]; then
                        local win=$(basename "$stale_file" | sed 's/win_//;s/_stale.txt//')
                        structured_log INFO "Replayer: sending recovery step to $win"
                        tmux send-keys -t "hermes-mesh:$win" "检查并继续执行任务" C-m 2>/dev/null || true
                        break  # 只执行一个步骤
                    fi
                fi
            done
            ;;
        escalator)
            # 检查极端停滞并强制处理
            for stale_file in "$LOG_DIR/win_*_stale.txt"; do
                if [ -f "$stale_file" ]; then
                    local count=$(cat "$stale_file")
                    if [ "$count" -ge 30 ]; then
                        local win=$(basename "$stale_file" | sed 's/win_//;s/_stale.txt//')
                        structured_log WARN "Escalator: extreme stall detected on $win ($count cycles)"
                        # 写入 ESCALATE.md
                        local task_dir=$(find "$VAULT/Tasks" -name "RESUME.md" -exec grep -l "status: active" {} \; | head -1 | xargs dirname)
                        if [ -d "$task_dir" ]; then
                            cat > "$task_dir/ESCALATE.md" << EOF
# Escalation Alert - $(date '+%F %T')

Window: $win
Stale cycles: $count
Action: Force restart recommended

## Recovery Steps
1. tmux kill-window -t hermes-mesh:$win
2. tmux new-window -t hermes-mesh -n $win
3. Restart agent in window
EOF
                            structured_log WARN "Escalate.md written to $task_dir"
                        fi
                        break
                    fi
                fi
            done
            ;;
        validator)
            # 验证 Obsidian Task Memory 结构
            structured_log INFO "Validator: checking task memory structure"
            for task_dir in "$VAULT/Tasks"/*/; do
                if [ -d "$task_dir" ] && [ "$(basename "$task_dir")" != "Session-Resume-Workflow" ]; then
                    # 检查必需文件
                    for file in RESUME.md CHECKLIST.md; do
                        if [ ! -f "$task_dir/$file" ]; then
                            structured_log WARN "Missing $file in $(basename "$task_dir)"
                        fi
                    done
                fi
            done
            ;;
        smoke-test)
            structured_log INFO "Smoke test: checking system health"
            # 基本健康检查
            systemctl --user is-active hermes-gateway >/dev/null 2>&1 && structured_log OK "Gateway active" || structured_log ERROR "Gateway inactive"
            tmux has-session -t hermes-mesh 2>/dev/null && structured_log OK "tmux session exists" || structured_log WARN "tmux session missing"
            ;;
        *)
            structured_log WARN "Unknown job name: $JOB_NAME"
            ;;
    esac

    structured_log OK "Job $JOB_NAME completed"
    return 0
}

# 主逻辑
{
    # flock 文件描述符
    exec 200>"$LOCK_DIR/$JOB_NAME.lock"

    case $ACTION in
        run)
            # 先检查 loop state
            if check_loop_state; then
                run_with_lock
            fi
            ;;
        status)
            echo "Lock status for $JOB_NAME:"
            if flock -n 200; then
                echo "  Lock: FREE (no instance running)"
            else
                echo "  Lock: HELD (instance running)"
            fi
            ;;
        check-loop-state)
            check_loop_state
            ;;
        *)
            echo "Unknown action: $ACTION"
            echo "Usage: hermes-keepalive-cron.sh <job_name> <run|status|check-loop-state>"
            exit 1
            ;;
    esac

}  # flock 在子 shell 结束时自动释放

exit 0