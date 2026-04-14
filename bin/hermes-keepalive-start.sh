#!/usr/bin/env bash
# ============================================================
# Hermes Keep-Alive 整合启动脚本
#
# 功能：
#   1. 启动/检查 hermes-mesh tmux 会话
#   2. 启动/检查 hermes-gateway systemd 服务
#   3. 创建 Obsidian Task Memory 结构
#   4. 启动 watchdog 监控窗口
#   5. 设置 Loop state 为 armed
#
# 使用：
#   hermes-keepalive-start.sh
# ============================================================

set -euo pipefail

SESSION_NAME="${HERMES_SESSION_NAME:-hermes-mesh}"
VAULT="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/Obsidian Vault}"
WATCHDOG_SCRIPT="$HOME/.hermes/bin/hermes-watchdog.sh"
CLEANUP_SCRIPT="$HOME/.hermes/bin/hermes-mesh-cleanup.sh"
SKIP_CLEANUP="${1:-}"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${CYAN}"
echo "╔══════════════════════════════════════════════════════════╗"
echo "║     Hermes Keep-Alive + tmux 整合启动                    ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo -e "${NC}"
echo

# ========== Step 0: 启动前清理（解决竞态条件）==========
if [ "$SKIP_CLEANUP" != "--skip-cleanup" ]; then
    echo -e "${BLUE}[0/6] 启动前清理检查...${NC}"

    if [ -f "$CLEANUP_SCRIPT" ]; then
        # 检查会话健康状态，如果不健康则清理
        $CLEANUP_SCRIPT 2>&1 | tail -5 || true
    else
        echo -e "  ${YELLOW}! 清理脚本不存在，跳过${NC}"
    fi
    echo
fi

# ========== Step 1: 检查 hermes-mesh tmux 会话 ==========
echo -e "${BLUE}[1/6] 检查 hermes-mesh tmux 会话...${NC}"

if tmux has-session -t "${SESSION_NAME}" 2>/dev/null; then
    echo -e "  ${GREEN}✓ hermes-mesh 会话已存在${NC}"
    tmux list-windows -t "${SESSION_NAME}" -F '  #{window_name} (#{window_panes} panes)'
else
    echo -e "  ${YELLOW}! hermes-mesh 会话不存在，正在创建...${NC}"
    # 使用现有的 hermes-mesh.sh 创建会话
    if [ -f "$HOME/.hermes/bin/hermes-mesh.sh" ]; then
        # 在后台创建会话（不附加）
        export HERMES_SESSION_NAME="${SESSION_NAME}"
        $HOME/.hermes/bin/hermes-mesh.sh &
        sleep 5
        echo -e "  ${GREEN}✓ hermes-mesh 会话已创建${NC}"
    else
        echo -e "  ${RED}✗ hermes-mesh.sh 不存在，请先运行 hmesh${NC}"
        exit 1
    fi
fi

# ========== Step 2: 检查 Hermes Gateway ==========
echo
echo -e "${BLUE}[2/6] 检查 Hermes Gateway 服务...${NC}"

if systemctl --user is-active hermes-gateway >/dev/null 2>&1; then
    echo -e "  ${GREEN}✓ hermes-gateway 服务运行中${NC}"
    systemctl --user status hermes-gateway --no-pager | head -3
else
    echo -e "  ${YELLOW}! hermes-gateway 未运行，正在启动...${NC}"
    systemctl --user start hermes-gateway
    sleep 3
    if systemctl --user is-active hermes-gateway >/dev/null 2>&1; then
        echo -e "  ${GREEN}✓ hermes-gateway 已启动${NC}"
    else
        echo -e "  ${RED}✗ hermes-gateway 启动失败${NC}"
        exit 1
    fi
fi

# ========== Step 3: 创建 Obsidian Task Memory 结构 ==========
echo
echo -e "${BLUE}[3/6] 创建 Obsidian Task Memory 结构...${NC}"

# 创建 Tasks 目录
mkdir -p "${VAULT}/Tasks"
mkdir -p "${VAULT}/Tasks/Session-Resume-Workflow"

echo -e "  ${GREEN}✓ Tasks 目录已创建: ${VAULT}/Tasks${NC}"

# 创建 LOOP-STATE.md
LOOP_STATE_FILE="${VAULT}/Tasks/Session-Resume-Workflow/LOOP-STATE.md"
if [ ! -f "$LOOP_STATE_FILE" ]; then
    cat > "$LOOP_STATE_FILE" << 'EOF'
# Loop State

state: armed

Last armed:
Last disarmed:
Total runs: 0

## Notes
- armed: Keep-Alive Loop 将正常运行
- disarmed: Keep-Alive Loop 将跳过执行
EOF
fi

# 更新 state 为 armed 并记录时间
sed -i "s/state: .*/state: armed/" "$LOOP_STATE_FILE"
sed -i "s/Last armed: .*/Last armed: $(date '+%F %T')/" "$LOOP_STATE_FILE"
echo -e "  ${GREEN}✓ Loop state 已设置为 armed${NC}"

# 创建 WORKFLOW-INDEX.md (如果不存在)
WORKFLOW_INDEX="${VAULT}/Tasks/WORKFLOW-INDEX.md"
if [ ! -f "$WORKFLOW_INDEX" ]; then
    cat > "$WORKFLOW_INDEX" << 'EOF'
# Workflow Index

## Active Tasks
<!-- 自动维护：列出 RESUME.md status=active 的任务 -->

## Recent Tasks
<!-- 自动维护：最近更新的任务 -->

## Stalled Tasks
<!-- Watchdog 自动添加 -->

## Memory Capacity
- Built-in MEMORY.md: OK
EOF
fi
echo -e "  ${GREEN}✓ WORKFLOW-INDEX.md 已创建${NC}"

# ========== Step 4: 检查/启动 watchdog 窗口 ==========
echo
echo -e "${BLUE}[4/6] 启动 Watchdog 监控窗口...${NC}"

if [ ! -f "$WATCHDOG_SCRIPT" ]; then
    echo -e "  ${RED}✗ hermes-watchdog.sh 不存在${NC}"
    echo -e "  ${YELLOW}  请先运行: 创建 hermes-watchdog.sh 脚本${NC}"
else
    if tmux list-windows -t "${SESSION_NAME}" -F '#{window_name}' | grep -qx "watchdog" 2>/dev/null; then
        echo -e "  ${GREEN}✓ watchdog 窗口已存在${NC}"
    else
        echo -e "  ${YELLOW}! 创建 watchdog 窗口...${NC}"
        tmux new-window -t "${SESSION_NAME}" -n watchdog
        sleep 1
        tmux send-keys -t "${SESSION_NAME}:watchdog" "cd \$HOME/.hermes && HERMES_SESSION_NAME='${SESSION_NAME}' ~/.hermes/bin/hermes-watchdog.sh" C-m
        echo -e "  ${GREEN}✓ watchdog 窗口已创建并启动${NC}"
    fi
fi

# ========== Step 5: 验证 Cron Jobs ==========
echo
echo -e "${BLUE}[5/6] 检查 Keep-Alive Cron Jobs...${NC}"

# 检查现有的 cron jobs
if hermes cron list 2>/dev/null | grep -q "keep-alive"; then
    echo -e "  ${GREEN}✓ Keep-Alive cron jobs 已配置${NC}"
    hermes cron list | grep "keep-alive"
else
    echo -e "  ${YELLOW}! Keep-Alive cron jobs 未配置${NC}"
    echo -e "  ${CYAN}  提示: 手动配置 cron jobs:${NC}"
    echo "    hermes cron create --name 'keep-alive-watchdog' --skill 'keep-alive-loop' --interval 15m"
    echo "    hermes cron create --name 'keep-alive-replayer' --skill 'keep-alive-loop' --interval 30m"
    echo "    hermes cron create --name 'keep-alive-escalator' --skill 'keep-alive-loop' --interval 60m"
fi

# ========== 完成 ==========
echo
echo -e "${GREEN}╔══════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║                    整合启动完成                           ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════════════════════╝${NC}"
echo
echo "配置摘要:"
echo -e "  ${CYAN}tmux 会话:${NC}     ${SESSION_NAME}"
echo -e "  ${CYAN}窗口列表:${NC}     orchestrator, worker-code, worker-verify, monitor, watchdog"
echo -e "  ${CYAN}Obsidian vault:${NC} ${VAULT}"
echo -e "  ${CYAN}Loop state:${NC}    armed"
echo -e "  ${CYAN}Watchdog:${NC}      运行中"
echo
echo "控制命令:"
echo "  hmesh                          # 附加 tmux 会话"
echo "  hgoal \"目标\"                   # 发送目标到 orchestrator"
echo "  hermes-keepalive-stop.sh       # 停止整合 (设置 loop state 为 disarmed)"
echo "  hermes-watchdog.sh --status    # 查看 watchdog 状态"
echo "  hermes-watchdog.sh --reset     # 重置停滞计数器"
echo
echo "查看监控:"
echo "  tmux attach -t ${SESSION_NAME}:watchdog    # 查看 watchdog 实时监控"
echo "  tail -f /tmp/hermes-watchdog/watchdog.log  # 查看 watchdog 日志"
echo