#!/usr/bin/env bash
# ============================================================
# Hermes Keep-Alive 整合停止脚本
#
# 功能：
#   1. 设置 Loop state 为 disarmed (Keep-Alive cron jobs 将跳过)
#   2. 关闭 watchdog 窗口
#   3. 清理 watchdog 状态文件
#   4. 保留 hermes-mesh 和 gateway 运行
#
# 使用：
#   hermes-keepalive-stop.sh
# ============================================================

set -euo pipefail

SESSION_NAME="${HERMES_SESSION_NAME:-hermes-mesh}"
VAULT="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/Obsidian Vault}"
WATCHDOG_DIR="${HERMES_WATCHDOG_DIR:-/tmp/hermes-watchdog}"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${CYAN}"
echo "╔══════════════════════════════════════════════════════════╗"
echo "║              Hermes Keep-Alive 停止                      ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo -e "${NC}"
echo

# ========== Step 1: 设置 Loop state 为 disarmed ==========
echo -e "${BLUE}[1/3] Disarm Keep-Alive Loop...${NC}"

LOOP_STATE_FILE="${VAULT}/Tasks/Session-Resume-Workflow/LOOP-STATE.md"

if [ -f "$LOOP_STATE_FILE" ]; then
    # 更新 state 为 disarmed
    sed -i "s/state: .*/state: disarmed/" "$LOOP_STATE_FILE"
    sed -i "s/Last disarmed: .*/Last disarmed: $(date '+%F %T')/" "$LOOP_STATE_FILE"

    echo -e "  ${GREEN}✓ Loop state 已设置为 disarmed${NC}"
    echo "  Keep-Alive cron jobs 将跳过执行"
else
    echo -e "  ${YELLOW}! LOOP-STATE.md 不存在${NC}"
    echo "  创建文件并设置 disarmed..."

    mkdir -p "${VAULT}/Tasks/Session-Resume-Workflow"
    cat > "$LOOP_STATE_FILE" << EOF
# Loop State

state: disarmed

Last armed:
Last disarmed: $(date '+%F %T')
Total runs: 0

## Notes
- armed: Keep-Alive Loop 将正常运行
- disarmed: Keep-Alive Loop 将跳过执行
EOF
    echo -e "  ${GREEN}✓ LOOP-STATE.md 已创建并设置为 disarmed${NC}"
fi

# ========== Step 2: 关闭 watchdog 窗口 ==========
echo
echo -e "${BLUE}[2/3] 关闭 Watchdog 窗口...${NC}"

if tmux has-session -t "${SESSION_NAME}" 2>/dev/null; then
    if tmux list-windows -t "${SESSION_NAME}" -F '#{window_name}' | grep -qx "watchdog" 2>/dev/null; then
        # 发送 Ctrl+C 停止 watchdog 进程
        tmux send-keys -t "${SESSION_NAME}:watchdog" C-c 2>/dev/null || true
        sleep 2

        # 关闭窗口
        tmux kill-window -t "${SESSION_NAME}:watchdog" 2>/dev/null || true
        echo -e "  ${GREEN}✓ watchdog 窗口已关闭${NC}"
    else
        echo -e "  ${YELLOW}! watchdog 窗口不存在${NC}"
    fi
else
    echo -e "  ${YELLOW}! tmux 会话 ${SESSION_NAME} 不存在${NC}"
fi

# ========== Step 3: 清理 watchdog 状态文件 ==========
echo
echo -e "${BLUE}[3/3] 清理 Watchdog 状态文件...${NC}"

# 重置停滞计数器
for win in orchestrator worker-code worker-verify; do
    stale_file="$WATCHDOG_DIR/win_${win}_stale.txt"
    if [ -f "$stale_file" ]; then
        echo "0" > "$stale_file"
    fi
done

# 清理捕获文件（可选）
if [ -d "$WATCHDOG_DIR" ]; then
    rm -f "$WATCHDOG_DIR/win_*.txt" 2>/dev/null || true
fi

echo -e "  ${GREEN}✓ Watchdog 状态已清理${NC}"

# ========== 完成 ==========
echo
echo -e "${GREEN}╔══════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║                    停止完成                               ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════════════════════╝${NC}"
echo
echo "状态摘要:"
echo -e "  ${CYAN}Loop state:${NC}    disarmed (Keep-Alive 将跳过)"
echo -e "  ${CYAN}Watchdog:${NC}      已停止"
echo -e "  ${CYAN}tmux 会话:${NC}     ${SESSION_NAME} (保留运行)"
echo -e "  ${CYAN}Gateway:${NC}       hermes-gateway (保留运行)"
echo
echo "恢复运行:"
echo "  hermes-keepalive-start.sh     # 重新启动 Keep-Alive"
echo
echo "查看状态:"
echo "  cat ${VAULT}/Tasks/Session-Resume-Workflow/LOOP-STATE.md"