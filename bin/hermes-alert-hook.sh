#!/usr/bin/env bash
# ============================================================
# Hermes Alert Hook
#
# 功能：
#   1. 检测异常状态并发送告警
#   2. 支钉钉/飞书/邮件通知
#   3. 可配置告警阈值和静默时间
#
# 使用：
#   hermes-alert-hook.sh [--test]
#
# 配置文件: ~/.hermes/config/alert-config.json
# ============================================================

set -euo pipefail

CONFIG_FILE="$HOME/.hermes/config/alert-config.json"
ALERT_STATE_DIR="/tmp/hermes-alerts"
VAULT="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/Obsidian Vault}"
WATCHDOG_DIR="/tmp/hermes-watchdog"

mkdir -p "$ALERT_STATE_DIR"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# 加载配置
load_config() {
    if [ -f "$CONFIG_FILE" ]; then
        DINGTALK_WEBHOOK=$(jq -r '.dingtalk_webhook // empty' "$CONFIG_FILE" 2>/dev/null)
        FEISHU_WEBHOOK=$(jq -r '.feishu_webhook // empty' "$CONFIG_FILE" 2>/dev/null)
        EMAIL_RECIPIENT=$(jq -r '.email_recipient // empty' "$CONFIG_FILE" 2>/dev/null)
        ALERT_THRESHOLD=$(jq -r '.alert_threshold // 40' "$CONFIG_FILE" 2>/dev/null)
        SILENCE_MINUTES=$(jq -r '.silence_minutes // 30' "$CONFIG_FILE" 2>/dev/null)
    else
        DINGTALK_WEBHOOK="${HERMES_DINGTALK_WEBHOOK:-}"
        FEISHU_WEBHOOK="${HERMES_FEISHU_WEBHOOK:-}"
        EMAIL_RECIPIENT="${HERMES_ALERT_EMAIL:-}"
        ALERT_THRESHOLD="${HERMES_ALERT_THRESHOLD:-40}"
        SILENCE_MINUTES="${HERMES_SILENCE_MINUTES:-30}"
    fi

    # 默认值
    ALERT_THRESHOLD="${ALERT_THRESHOLD:-40}"
    SILENCE_MINUTES="${SILENCE_MINUTES:-30}"
}

# 检查静默状态（防止告警风暴）
check_silence() {
    local alert_type="$1"
    local silence_file="$ALERT_STATE_DIR/${alert_type}_last_alert"

    if [ -f "$silence_file" ]; then
        local last_alert=$(cat "$silence_file")
        local now=$(date +%s)
        local diff=$((now - last_alert))

        if [ "$diff" -lt "$((SILENCE_MINUTES * 60))" ]; then
            return 0  # 在静默期，跳过
        fi
    fi

    return 1  # 不在静默期，可以发送
}

# 记录告警时间
record_alert() {
    local alert_type="$1"
    date +%s > "$ALERT_STATE_DIR/${alert_type}_last_alert"
}

# 发送钉钉告警
send_dingtalk() {
    local title="$1"
    local content="$2"

    if [ -z "$DINGTALK_WEBHOOK" ]; then
        return 1
    fi

    curl -s -X POST "$DINGTALK_WEBHOOK" \
        -H 'Content-Type: application/json' \
        -d "$(cat << EOF
{
    "msgtype": "markdown",
    "markdown": {
        "title": "$title",
        "text": "$content"
    }
}
EOF
)" >/dev/null 2>&1

    return $?
}

# 发送飞书告警
send_feishu() {
    local title="$1"
    local content="$2"

    if [ -z "$FEISHU_WEBHOOK" ]; then
        return 1
    fi

    curl -s -X POST "$FEISHU_WEBHOOK" \
        -H 'Content-Type: application/json' \
        -d "$(cat << EOF
{
    "msg_type": "interactive",
    "card": {
        "header": {
            "title": {
                "tag": "plain_text",
                "content": "$title"
            },
            "template": "red"
        },
        "elements": [
            {
                "tag": "div",
                "text": {
                    "tag": "plain_text",
                    "content": "$content"
                }
            }
        ]
    }
}
EOF
)" >/dev/null 2>&1

    return $?
}

# 发送邮件告警
send_email() {
    local subject="$1"
    local body="$2"

    if [ -z "$EMAIL_RECIPIENT" ]; then
        return 1
    fi

    # 使用系统 mail 命令（如果可用）
    if command -v mail >/dev/null; then
        echo "$body" | mail -s "$subject" "$EMAIL_RECIPIENT"
        return $?
    fi

    return 1
}

# 检测异常状态
detect_anomalies() {
    local anomalies=()

    # 1. Gateway 异常
    if ! systemctl --user is-active hermes-gateway >/dev/null 2>&1; then
        anomalies+=("gateway_down:Hermes Gateway 服务已停止")
    fi

    # 2. tmux 会话丢失
    if ! tmux has-session -t hermes-mesh 2>/dev/null; then
        anomalies+=("tmux_missing:hermes-mesh tmux 会话不存在")
    fi

    # 3. 窗口停滞
    for win in orchestrator worker-code worker-verify; do
        local stale_file="$WATCHDOG_DIR/win_${win}_stale.txt"
        if [ -f "$stale_file" ]; then
            local count=$(cat "$stale_file")
            if [ "$count" -ge 20 ]; then
                anomalies+=("window_stale_$win:窗口 $win 停滞 $count 个周期")
            fi
        fi
    done

    # 4. Loop state 异常
    local loop_state_file="$VAULT/Tasks/Session-Resume-Workflow/LOOP-STATE.md"
    if [ -f "$loop_state_file" ]; then
        local state=$(grep "state:" "$loop_state_file" | head -1 | cut -d: -f2 | tr -d ' ')
        if [ "$state" != "armed" ] && [ "$state" != "disarmed" ]; then
            anomalies+=("loop_state_invalid:Loop state 无效: $state")
        fi
    fi

    # 5. 健康分数过低
    local health_score=$(~/.hermes/bin/hermes-health-endpoint.sh score 2>/dev/null)
    if [ -n "$health_score" ] && [ "$health_score" -lt "$ALERT_THRESHOLD" ]; then
        anomalies+=("health_low:健康分数过低: $health_score")
    fi

    return_anomalies "${anomalies[@]}"
}

return_anomalies() {
    local arr=("$@")
    for item in "${arr[@]}"; do
        echo "$item"
    done
}

# 发送告警
send_alerts() {
    local anomalies=$(detect_anomalies)

    if [ -z "$anomalies" ]; then
        echo -e "${GREEN}✓ 无异常状态${NC}"
        return 0
    fi

    echo -e "${YELLOW}检测到异常:${NC}"
    echo "$anomalies"

    # 构建告警内容
    local anomaly_count=$(echo "$anomalies" | wc -l)
    local content="Hermes 系统告警\n\n时间: $(date '+%F %T')\n异常数量: $anomaly_count\n\n异常详情:\n"

    for anomaly in $anomalies; do
        local type=$(echo "$anomaly" | cut -d: -f1)
        local msg=$(echo "$anomaly" | cut -d: -f2-)
        content="${content}- $msg\n"

        # 检查静默状态
        if ! check_silence "$type"; then
            echo -e "${CYAN}发送告警: $type${NC}"

            # 尝试发送到各个渠道
            send_dingtalk "Hermes 告警" "$content" && echo "  ✓ 钉钉" || true
            send_feishu "Hermes 告警" "$content" && echo "  ✓ 飞书" || true
            send_email "Hermes 告警: $msg" "$content" && echo "  ✓ 邮件" || true

            # 记录告警时间
            record_alert "$type"
        else
            echo -e "${YELLOW}静默期，跳过: $type${NC}"
        fi
    done
}

# 测试告警
test_alert() {
    echo -e "${CYAN}发送测试告警...${NC}"

    local test_content="这是一条测试告警\n时间: $(date '+%F %T')\n来源: Hermes Alert Hook\n状态: 测试"

    send_dingtalk "Hermes 测试告警" "$test_content" && echo -e "  ${GREEN}✓ 钉钉发送成功${NC}" || echo -e "  ${YELLOW}! 钉钉未配置或发送失败${NC}"
    send_feishu "Hermes 测试告警" "$test_content" && echo -e "  ${GREEN}✓ 飞书发送成功${NC}" || echo -e "  ${YELLOW}! 飞书未配置或发送失败${NC}"
    send_email "Hermes 测试告警" "$test_content" && echo -e "  ${GREEN}✓ 邮件发送成功${NC}" || echo -e "  ${YELLOW}! 邮件未配置或发送失败${NC}"
}

# 创建默认配置
create_default_config() {
    if [ ! -f "$CONFIG_FILE" ]; then
        mkdir -p "$(dirname "$CONFIG_FILE")"
        cat > "$CONFIG_FILE" << EOF
{
    "dingtalk_webhook": "",
    "feishu_webhook": "",
    "email_recipient": "",
    "alert_threshold": 40,
    "silence_minutes": 30
}
EOF
        echo -e "${GREEN}✓ 已创建默认配置文件: $CONFIG_FILE${NC}"
        echo -e "${CYAN}请编辑配置文件设置 webhook 地址${NC}"
    fi
}

# 主逻辑
load_config

case "${1:-}" in
    --test|-t)
        test_alert
        ;;
    --config|-c)
        create_default_config
        echo "配置文件位置: $CONFIG_FILE"
        cat "$CONFIG_FILE"
        ;;
    --status|-s)
        detect_anomalies
        ;;
    --help|-h)
        echo "Usage: hermes-alert-hook.sh [OPTIONS]"
        echo ""
        echo "Options:"
        echo "  --test, -t      发送测试告警"
        echo "  --config, -c    创建/显示配置"
        echo "  --status, -s    检查异常状态"
        echo "  --help, -h      显示帮助"
        echo ""
        echo "环境变量:"
        echo "  HERMES_DINGTALK_WEBHOOK   钉钉 webhook URL"
        echo "  HERMES_FEISHU_WEBHOOK     飞书 webhook URL"
        echo "  HERMES_ALERT_EMAIL        告警邮件地址"
        echo "  HERMES_ALERT_THRESHOLD    健康分数告警阈值"
        echo "  HERMES_SILENCE_MINUTES    静默时间（分钟）"
        ;;
    *)
        send_alerts
        ;;
esac