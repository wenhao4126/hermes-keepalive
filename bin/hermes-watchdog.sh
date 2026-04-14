#!/usr/bin/env bash
# ============================================================
# Hermes Watchdog - tmux capture-pane 停滞检测
#
# 功能：
#   1. 每 60 秒捕获 tmux pane 内容
#   2. 与上一次捕获比较，检测停滞
#   3. 渐进式解锁：Enter → 提示 → 记录停滞
#
# 使用：
#   hermes-watchdog.sh                # 前台运行
#   hermes-watchdog.sh --daemon       # 后台运行
# ============================================================

set -euo pipefail

SESSION_NAME="${HERMES_SESSION_NAME:-hermes-mesh}"
WATCHDOG_DIR="${HERMES_WATCHDOG_DIR:-/tmp/hermes-watchdog}"
STALE_THRESHOLD="${HERMES_STALE_THRESHOLD:-15}"  # 15 分钟无变化 = 停滞
INTERVAL="${HERMES_WATCHDOG_INTERVAL:-60}"        # 60 秒轮询
DAEMON="${HERMES_WATCHDOG_DAEMON:-false}"
LOG_FILE="$WATCHDOG_DIR/watchdog.log"
STALLED_LOG="$WATCHDOG_DIR/stalled_tasks.log"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

mkdir -p "$WATCHDOG_DIR"

log() {
    local msg="$1"
    local ts="$(date '+%F %T')"
    echo "[$ts] $msg" >> "$LOG_FILE"
    if [[ "$DAEMON" != "true" ]]; then
        echo "[$ts] $msg"
    fi
}

VAULT="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/Obsidian Vault}"
HEARTBEAT_TOLERANCE="${HERMES_HEARTBEAT_TOLERANCE:-5}"  # 心跳容忍分钟数

# 检查活跃任务的心跳状态
# 返回: 0=有有效心跳(合法工作), 1=心跳过期或无心跳(可能停滞)
check_task_heartbeat() {
    local vault="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/Obsidian Vault}"

    if [ ! -d "$vault/Tasks" ]; then
        return 1  # 无任务目录，无法判断
    fi

    # 找到活跃任务
    for task_dir in "$vault/Tasks"/*/; do
        if [ -f "$task_dir/RESUME.md" ]; then
            local status=$(grep -i "Current status" "$task_dir/RESUME.md" 2>/dev/null | head -1 | cut -d: -f2 | tr -d ' ' | tr 'A-Z' 'a-z')
            if [ "$status" = "active" ] || [ "$status" = "working" ]; then
                # 检查心跳时间
                local heartbeat=$(grep "Last heartbeat" "$task_dir/RESUME.md" 2>/dev/null | head -1 | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}' | head -1)
                if [ -n "$heartbeat" ]; then
                    # 计算心跳距今的分钟数
                    local heartbeat_ts=$(date -d "$heartbeat" +%s 2>/dev/null || echo "0")
                    local now_ts=$(date +%s)
                    local diff_min=$(( (now_ts - heartbeat_ts) / 60 ))

                    if [ "$diff_min" -le "$HEARTBEAT_TOLERANCE" ]; then
                        echo "$diff_min"  # 返回心跳分钟数
                        return 0  # 有效心跳，正在合法工作
                    fi
                fi
            fi
        fi
    done

    return 1  # 无有效心跳
}

watchdog_check() {
    local window=$1
    local target="${SESSION_NAME}:${window}"

    # 检查窗口是否存在
    if ! tmux list-windows -t "${SESSION_NAME}" -F '#{window_name}' | grep -qx "${window}" 2>/dev/null; then
        return 2  # Window not found
    fi

    # 捕获 pane 内容
    local current_capture
    current_capture=$(tmux capture-pane -t "$target" -p -S -10 2>/dev/null || echo "")

    local prev_file="$WATCHDOG_DIR/win_${window}.txt"
    local stale_file="$WATCHDOG_DIR/win_${window}_stale.txt"
    local heartbeat_file="$WATCHDOG_DIR/win_${window}_heartbeat.txt"

    # 初始化计数器
    [ ! -f "$stale_file" ] && echo "0" > "$stale_file"

    # 检查任务心跳状态（区分合法工作和真正停滞）
    local heartbeat_ok=1
    local heartbeat_min=0
    check_task_heartbeat || heartbeat_ok=$?
    if [ "$heartbeat_ok" -eq 0 ]; then
        heartbeat_min=$(check_task_heartbeat)
        # 心跳有效，记录但不触发干预
        echo "$heartbeat_min" > "$heartbeat_file"
    else
        # 无有效心跳，删除心跳记录
        rm -f "$heartbeat_file"
    fi

    if [ -f "$prev_file" ]; then
        local prev_capture
        prev_capture=$(cat "$prev_file")

        if [ "$current_capture" = "$prev_capture" ]; then
            # 无变化 - 检查是否有有效心跳
            if [ "$heartbeat_ok" -eq 0 ]; then
                # 有有效心跳 = 正在合法工作，只记录不干预
                local count=$(cat "$stale_file")
                count=$((count + 1))
                echo "$count" > "$stale_file"
                log "${CYAN}ℹ Window $window: screen unchanged but heartbeat valid ($heartbeat_min min ago), cycle $count${NC}"
                # 不返回 STALE，继续观察
                return 0
            fi

            # 无变化且无心跳 - 增加停滞计数
            local count=$(cat "$stale_file")
            count=$((count + 1))
            echo "$count" > "$stale_file"

            if [ "$count" -ge "$STALE_THRESHOLD" ]; then
                echo "$count"  # 返回停滞次数
                return 1  # STALE
            fi
        else
            # 有变化 - 重置计数
            echo "0" > "$stale_file"
            rm -f "$heartbeat_file"
        fi
    fi

    # 保存当前捕获
    echo "$current_capture" > "$prev_file"

    return 0  # OK
}

try_unblock() {
    local window=$1
    local stale_count=$2
    local target="${SESSION_NAME}:${window}"

    case $stale_count in
        $STALE_THRESHOLD)
            # 第一级：发送 Enter (轻触唤醒)
            log "${YELLOW}⚠ Window $window: stale for $stale_count cycles, sending Enter${NC}"
            tmux send-keys -t "$target" Enter 2>/dev/null || true
            ;;
        $((STALE_THRESHOLD + 5)))
            # 第二级：发送提示继续
            log "${YELLOW}⚠ Window $window: still stale, sending prompt${NC}"
            tmux send-keys -t "$target" "请继续执行当前任务，检查是否有阻塞" C-m 2>/dev/null || true
            ;;
        $((STALE_THRESHOLD + 15)))
            # 第三级：记录停滞，写入 WATCHDOG.md
            log "${RED}🔴 Window $window: critical stall ($stale_count cycles), recording${NC}"
            echo "$(date '+%F %T'): Window $window stalled for $stale_count cycles" >> "$STALLED_LOG"

            # 如果有 Obsidian vault，写入 WATCHDOG.md
            local vault="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/Obsidian Vault}"
            if [ -d "$vault/Tasks" ]; then
                # 找到当前活跃任务
                for task_dir in "$vault/Tasks"/*/; do
                    if [ -f "$task_dir/RESUME.md" ]; then
                        local status=$(grep "Current status" "$task_dir/RESUME.md" | head -1 | cut -d: -f2 | tr -d ' ')
                        if [ "$status" = "active" ]; then
                            local task_name=$(basename "$task_dir")
                            cat > "$task_dir/WATCHDOG.md" << WATCHDOG_EOF
# Watchdog Alert - $(date '+%F %T')

Folder: $task_dir
Window: $window
Stale cycles: $stale_count (约 $((stale_count / 2)) 分钟)

## Why stalled
unknown

## Next action
检查窗口 $window 是否有阻塞，手动干预或重启任务

## Recovery
1. 附加 tmux 会话: tmux attach -t ${SESSION_NAME}
2. 检查窗口 $window 内容
3. 手动发送命令或重启
WATCHDOG_EOF
                            log "${RED}  Written WATCHDOG.md to $task_dir${NC}"
                            break
                        fi
                    fi
                done
            fi
            ;;
        $((STALE_THRESHOLD + 30)))
            # 第四级：极端情况 - 尝试 /clear
            log "${RED}🔴 Window $window: extreme stall, trying /clear${NC}"
            tmux send-keys -t "$target" "/clear" C-m 2>/dev/null || true
            sleep 3
            tmux send-keys -t "$target" "重新开始执行任务" C-m 2>/dev/null || true
            ;;
    esac
}

render_status() {
    if [[ "$DAEMON" == "true" ]]; then
        return
    fi

    clear
    echo -e "${CYAN}╔══════════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║            Hermes Watchdog Monitor                       ║${NC}"
    echo -e "${CYAN}╠══════════════════════════════════════════════════════════╣${NC}"
    echo -e "${CYAN}║ Session: ${SESSION_NAME}                                   ║${NC}"
    echo -e "${CYAN}║ Threshold: ${STALE_THRESHOLD} cycles (${STALE_THRESHOLD} min)              ║${NC}"
    echo -e "${CYAN}║ Interval: ${INTERVAL}s                                     ║${NC}"
    echo -e "${CYAN}║ Time: $(date '+%F %T')                            ║${NC}"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════════╝${NC}"
    echo
}

# 处理命令行参数
case "${1:-}" in
    --daemon|-d)
        DAEMON="true"
        ;;
    --status|-s)
        # 显示当前状态
        echo "Watchdog Status:"
        for win in orchestrator worker-code worker-verify; do
            stale_file="$WATCHDOG_DIR/win_${win}_stale.txt"
            if [ -f "$stale_file" ]; then
                count=$(cat "$stale_file")
                if [ "$count" -ge "$STALE_THRESHOLD" ]; then
                    echo -e "  ${RED}⚠ $win: STALE ($count cycles)${NC}"
                else
                    echo -e "  ${GREEN}✓ $win: OK ($count cycles)${NC}"
                fi
            else
                echo -e "  ${GREEN}✓ $win: OK (not tracked)${NC}"
            fi
        done
        exit 0
        ;;
    --reset|-r)
        # 重置所有计数器
        for win in orchestrator worker-code worker-verify; do
            echo "0" > "$WATCHDOG_DIR/win_${win}_stale.txt"
        done
        rm -f "$WATCHDOG_DIR/win_*.txt"
        echo "Watchdog counters reset"
        exit 0
        ;;
    --help|-h)
        echo "Usage: hermes-watchdog.sh [OPTIONS]"
        echo ""
        echo "Options:"
        echo "  --daemon, -d    Run in background (daemon mode)"
        echo "  --status, -s    Show current watchdog status"
        echo "  --reset, -r     Reset all stale counters"
        echo "  --help, -h      Show this help"
        echo ""
        echo "Environment variables:"
        echo "  HERMES_SESSION_NAME    tmux session name (default: hermes-mesh)"
        echo "  HERMES_STALE_THRESHOLD stale threshold in cycles (default: 15)"
        echo "  HERMES_WATCHDOG_INTERVAL poll interval in seconds (default: 60)"
        echo "  OBSIDIAN_VAULT_PATH    Obsidian vault path for WATCHDOG.md"
        exit 0
        ;;
esac

# 检查 tmux 会话是否存在
if ! tmux has-session -t "${SESSION_NAME}" 2>/dev/null; then
    log "${RED}Error: tmux session '${SESSION_NAME}' not found${NC}"
    log "Run 'hmesh' first to create the session"
    exit 1
fi

log "${GREEN}Watchdog started for session '${SESSION_NAME}'${NC}"
log "Threshold: ${STALE_THRESHOLD} cycles, Interval: ${INTERVAL}s"

# 主循环
while true; do
    render_status

    for win in orchestrator worker-code worker-verify; do
        stale_count=0
        rc=0

        watchdog_check "$win" || rc=$?
        stale_count=$(cat "$WATCHDOG_DIR/win_${win}_stale.txt" 2>/dev/null || echo "0")

        case $rc in
            0)   # OK
                if [[ "$DAEMON" != "true" ]]; then
                    echo -e "  ${GREEN}✓ ${win}: OK (${stale_count} cycles)${NC}"
                fi
                ;;
            1)   # STALE
                if [[ "$DAEMON" != "true" ]]; then
                    echo -e "  ${RED}⚠ ${win}: STALE (${stale_count} cycles)${NC}"
                fi
                try_unblock "$win" "$stale_count"
                ;;
            2)   # Window not found
                if [[ "$DAEMON" != "true" ]]; then
                    echo -e "  ${YELLOW}? ${win}: Window not found${NC}"
                fi
                ;;
        esac
    done

    if [[ "$DAEMON" != "true" ]]; then
        echo
        echo "Press Ctrl+C to stop"
    fi

    sleep "${INTERVAL}"
done