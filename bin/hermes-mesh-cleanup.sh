#!/usr/bin/env bash
# ============================================================
# Hermes Mesh 清理脚本
#
# 功能：
#   在系统启动或服务重启前清理可能残留的 tmux 会话
#   避免 systemd 与 tmux 的启动竞态条件
#
# 使用：
#   hermes-mesh-cleanup.sh [--force]
#
# ============================================================

set -euo pipefail

SESSION_NAME="${HERMES_SESSION_NAME:-hermes-mesh}"
FORCE="${1:-}"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

log() {
    echo "[$(date '+%F %T')] $1"
}

# 检查 tmux 会话健康状态
check_session_health() {
    local session="$1"

    if ! tmux has-session -t "$session" 2>/dev/null; then
        return 1  # 会话不存在
    fi

    # 检查每个窗口是否有活跃进程
    local windows=$(tmux list-windows -t "$session" -F '#{window_name}')
    local unhealthy=0

    for win in $windows; do
        local pane_pid=$(tmux list-panes -t "$session:$win" -F '#{pane_pid}' 2>/dev/null | head -1)

        # 检查进程是否仍在运行
        if [ -n "$pane_pid" ]; then
            if ! ps -p "$pane_pid" > /dev/null 2>&1; then
                log "${YELLOW}! Window $win: pane process (PID $pane_pid) not running${NC}"
                unhealthy=$((unhealthy + 1))
            fi
        fi
    done

    if [ "$unhealthy" -gt 0 ]; then
        return 2  # 会话存在但不健康
    fi

    return 0  # 会话健康
}

# 清理残留会话
cleanup_session() {
    local session="$1"

    log "${CYAN}Cleaning up session: $session${NC}"

    # 保存当前会话状态（如果 continuum 可用）
    if tmux show-option -gv @continuum-save-interval 2>/dev/null | grep -q "[0-9]"; then
        log "  Saving tmux session state (continuum)..."
        # 触发 continuum 保存
        tmux run-shell ~/.config/tmux/plugins/tmux-continuum/scripts/save.sh 2>/dev/null || true
    fi

    # 杀掉会话
    log "  Killing session..."
    tmux kill-session -t "$session" 2>/dev/null || true

    # 清理 watchdog 状态文件
    WATCHDOG_DIR="${HERMES_WATCHDOG_DIR:-/tmp/hermes-watchdog}"
    if [ -d "$WATCHDOG_DIR" ]; then
        log "  Cleaning watchdog state files..."
        rm -f "$WATCHDOG_DIR/win_*.txt"
        rm -f "$WATCHDOG_DIR/*.log"
    fi

    log "${GREEN}✓ Cleanup complete${NC}"
}

# 主逻辑
echo -e "${CYAN}╔══════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║              Hermes Mesh Cleanup                         ║${NC}"
echo -e "${CYAN}╚══════════════════════════════════════════════════════════╝${NC}"
echo

# 检查会话状态
check_session_health "$SESSION_NAME"
health_rc=$?

case $health_rc in
    0)
        log "${GREEN}✓ Session '$SESSION_NAME' is healthy${NC}"
        if [ "$FORCE" = "--force" ]; then
            log "${YELLOW}! Force cleanup requested${NC}"
            cleanup_session "$SESSION_NAME"
        else
            log "  No cleanup needed. Use --force to force cleanup."
        fi
        ;;
    1)
        log "${GREEN}✓ Session '$SESSION_NAME' does not exist${NC}"
        log "  No cleanup needed."
        ;;
    2)
        log "${YELLOW}! Session '$SESSION_NAME' exists but is unhealthy${NC}"
        log "${RED}  Performing cleanup...${NC}"
        cleanup_session "$SESSION_NAME"
        ;;
esac

echo
echo "Cleanup status: Complete"
exit 0