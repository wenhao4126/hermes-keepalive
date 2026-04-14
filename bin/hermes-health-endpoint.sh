#!/usr/bin/env bash
# ============================================================
# Hermes Health Endpoint
#
# 功能：
#   1. HTTP 健康检查端点 (简单 HTTP server)
#   2. 结构化状态输出
#   3. 支持 Prometheus metrics 格式
#
# 使用：
#   hermes-health-endpoint.sh [--port 9090] [--metrics]
#
# ============================================================

set -euo pipefail

PORT="${HERMES_HEALTH_PORT:-9090}"
OUTPUT_MODE="${1:-status}"
METRICS_DIR="/tmp/hermes-metrics"
VAULT="${OBSIDIAN_VAULT_PATH:-$HOME/Documents/Obsidian Vault}"
WATCHDOG_DIR="/tmp/hermes-watchdog"

mkdir -p "$METRICS_DIR"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# 收集系统状态
collect_metrics() {
    local ts=$(date +%s)

    # Gateway status
    local gateway_status=0
    systemctl --user is-active hermes-gateway >/dev/null 2>&1 && gateway_status=1

    # tmux session status
    local tmux_status=0
    tmux has-session -t hermes-mesh 2>/dev/null && tmux_status=1

    # Window count
    local window_count=0
    tmux list-windows -t hermes-mesh -F '#{window_name}' 2>/dev/null | wc -l || window_count=0

    # Loop state
    local loop_state="unknown"
    local loop_state_file="$VAULT/Tasks/Session-Resume-Workflow/LOOP-STATE.md"
    if [ -f "$loop_state_file" ]; then
        loop_state=$(grep "state:" "$loop_state_file" | head -1 | cut -d: -f2 | tr -d ' ')
    fi

    # Stale counts
    local stale_orchestrator=0
    local stale_worker_code=0
    local stale_worker_verify=0
    [ -f "$WATCHDOG_DIR/win_orchestrator_stale.txt" ] && stale_orchestrator=$(cat "$WATCHDOG_DIR/win_orchestrator_stale.txt")
    [ -f "$WATCHDOG_DIR/win_worker-code_stale.txt" ] && stale_worker_code=$(cat "$WATCHDOG_DIR/win_worker-code_stale.txt")
    [ -f "$WATCHDOG_DIR/win_worker-verify_stale.txt" ] && stale_worker_verify=$(cat "$WATCHDOG_DIR/win_worker-verify_stale.txt")

    # Cron jobs count
    local cron_count=0
    hermes cron list 2>/dev/null | grep -c "Name:" || cron_count=0

    # 写入 metrics 文件
    cat > "$METRICS_DIR/hermes_metrics.prom" << EOF
# HELP hermes_gateway_status Hermes Gateway service status (1=active, 0=inactive)
# TYPE hermes_gateway_status gauge
hermes_gateway_status $gateway_status

# HELP hermes_tmux_session_status Hermes tmux session status (1=exists, 0=missing)
# TYPE hermes_tmux_session_status gauge
hermes_tmux_session_status $tmux_status

# HELP hermes_tmux_window_count Number of windows in hermes-mesh session
# TYPE hermes_tmux_window_count gauge
hermes_tmux_window_count $window_count

# HELP hermes_loop_state_armed Keep-Alive loop armed status (1=armed, 0=disarmed)
# TYPE hermes_loop_state_armed gauge
hermes_loop_state_armed $( [ "$loop_state" = "armed" ] && echo 1 || echo 0 )

# HELP hermes_window_stale_count Stale cycle count for each window
# TYPE hermes_window_stale_count gauge
hermes_window_stale_count{window="orchestrator"} $stale_orchestrator
hermes_window_stale_count{window="worker-code"} $stale_worker_code
hermes_window_stale_count{window="worker-verify"} $stale_worker_verify

# HELP hermes_cron_jobs_count Number of active cron jobs
# TYPE hermes_cron_jobs_count gauge
hermes_cron_jobs_count $cron_count

# HELP herms_health_score Overall health score (0-100)
# TYPE hermes_health_score gauge
hermes_health_score $( calculate_health_score "$gateway_status" "$tmux_status" "$window_count" "$loop_state" "$stale_orchestrator" "$stale_worker_code" "$stale_worker_verify" )
EOF
}

# 计算健康分数
calculate_health_score() {
    local gateway=$1
    local tmux=$2
    local windows=$3
    local loop=$4
    local stale_o=$5
    local stale_w=$6
    local stale_v=$7

    local score=0

    # Gateway (30 points)
    [ "$gateway" -eq 1 ] && score=$((score + 30))

    # tmux session (20 points)
    [ "$tmux" -eq 1 ] && score=$((score + 20))

    # Windows (10 points per window, max 50)
    score=$((score + windows * 10))
    [ "$score" -gt 50 ] && score=50

    # Loop armed (10 points)
    [ "$loop" = "armed" ] && score=$((score + 10))

    # Deduct for stale windows
    local max_stale=$((stale_o > stale_w ? stale_o : stale_w))
    max_stale=$((max_stale > stale_v ? max_stale : stale_v))
    score=$((score - max_stale / 3))

    # Clamp to 0-100
    [ "$score" -lt 0 ] && score=0
    [ "$score" -gt 100 ] && score=100

    echo "$score"
}

# 输出状态 JSON
output_status_json() {
    collect_metrics

    local health_score=$(grep "hermes_health_score" "$METRICS_DIR/hermes_metrics.prom" | cut -d' ' -f2)

    cat << JSONEOF
{
  "timestamp": "$(date -Iseconds)",
  "health_score": $health_score,
  "components": {
    "gateway": {
      "status": "$(systemctl --user is-active hermes-gateway 2>/dev/null || echo 'inactive')",
      "uptime": "$(systemctl --user show hermes-gateway --property=ActiveEnterTimestamp --value 2>/dev/null || echo 'unknown')"
    },
    "tmux": {
      "session": "$(tmux has-session -t hermes-mesh 2>/dev/null && echo 'exists' || echo 'missing')",
      "windows": $(tmux list-windows -t hermes-mesh -F '#{window_name}' 2>/dev/null | wc -l || echo 0)
    },
    "loop_state": "$(grep "state:" "$VAULT/Tasks/Session-Resume-Workflow/LOOP-STATE.md" 2>/dev/null | head -1 | cut -d: -f2 | tr -d ' ' || echo 'unknown')",
    "cron_jobs": $(hermes cron list 2>/dev/null | grep -c "Name:" || echo 0),
    "stale_windows": {
      "orchestrator": $(cat "$WATCHDOG_DIR/win_orchestrator_stale.txt" 2>/dev/null || echo 0),
      "worker-code": $(cat "$WATCHDOG_DIR/win_worker-code_stale.txt" 2>/dev/null || echo 0),
      "worker-verify": $(cat "$WATCHDOG_DIR/win_worker-verify_stale.txt" 2>/dev/null || echo 0)
    }
  },
  "alerts": []
}
JSONEOF
}

# 输出 Prometheus metrics
output_metrics() {
    collect_metrics
    cat "$METRICS_DIR/hermes_metrics.prom"
}

# 输出人类可读状态
output_status_human() {
    collect_metrics

    local health_score=$(grep "^hermes_health_score " "$METRICS_DIR/hermes_metrics.prom" | awk '{print $2}')

    echo -e "${CYAN}╔══════════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║              Hermes Health Status                        ║${NC}"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════════╝${NC}"
    echo

    # Health score with color
    if [ "$health_score" -ge 80 ]; then
        echo -e "Health Score: ${GREEN}$health_score${NC} (Excellent)"
    elif [ "$health_score" -ge 60 ]; then
        echo -e "Health Score: ${YELLOW}$health_score${NC} (Good)"
    elif [ "$health_score" -ge 40 ]; then
        echo -e "Health Score: ${YELLOW}$health_score${NC} (Fair)"
    else
        echo -e "Health Score: ${RED}$health_score${NC} (Poor)"
    fi

    echo
    echo "Components:"
    echo -e "  Gateway:     $(systemctl --user is-active hermes-gateway 2>/dev/null && echo -e "${GREEN}✓ active${NC}" || echo -e "${RED}✗ inactive${NC}")"
    echo -e "  tmux:        $(tmux has-session -t hermes-mesh 2>/dev/null && echo -e "${GREEN}✓ exists${NC}" || echo -e "${RED}✗ missing${NC}")"
    echo -e "  Windows:     $(tmux list-windows -t hermes-mesh -F '#{window_name}' 2>/dev/null | wc -l || echo 0)"
    echo -e "  Loop State:  $(grep "state:" "$VAULT/Tasks/Session-Resume-Workflow/LOOP-STATE.md" 2>/dev/null | head -1 | cut -d: -f2 | tr -d ' ' || echo 'unknown')"
    echo -e "  Cron Jobs:   $(hermes cron list 2>/dev/null | grep -c "Name:" || echo 0)"

    echo
    echo "Window Stale Status:"
    for win in orchestrator worker-code worker-verify; do
        local stale=$(cat "$WATCHDOG_DIR/win_${win}_stale.txt" 2>/dev/null || echo 0)
        if [ "$stale" -ge 15 ]; then
            echo -e "  $win: ${RED}⚠ STALE ($stale cycles)${NC}"
        elif [ "$stale" -ge 10 ]; then
            echo -e "  $win: ${YELLOW}! warning ($stale cycles)${NC}"
        else
            echo -e "  $win: ${GREEN}✓ OK ($stale cycles)${NC}"
        fi
    done
}

# 启动简单 HTTP server
start_http_server() {
    echo -e "${CYAN}Starting Hermes Health HTTP Server on port $PORT...${NC}"
    echo "Endpoints:"
    echo "  http://localhost:$PORT/status     - JSON status"
    echo "  http://localhost:$PORT/metrics    - Prometheus metrics"
    echo "  http://localhost:$PORT/health     - Simple health check"
    echo

    # 使用 Python 简单 HTTP server (如果可用)
    if command -v python3 >/dev/null; then
        cd "$METRICS_DIR"
        python3 -c "
import http.server
import socketserver
import json
import os
import subprocess

PORT = $PORT

class HermesHandler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/status':
            self.send_response(200)
            self.send_header('Content-type', 'application/json')
            self.end_headers()
            result = subprocess.run(['~/.hermes/bin/hermes-health-endpoint.sh', 'json'], capture_output=True, text=True)
            self.wfile.write(result.stdout.encode())
        elif self.path == '/metrics':
            self.send_response(200)
            self.send_header('Content-type', 'text/plain')
            self.end_headers()
            result = subprocess.run(['~/.hermes/bin/hermes-health-endpoint.sh', 'metrics'], capture_output=True, text=True)
            self.wfile.write(result.stdout.encode())
        elif self.path == '/health':
            score = subprocess.run(['~/.hermes/bin/hermes-health-endpoint.sh', 'score'], capture_output=True, text=True).stdout.strip()
            if int(score) >= 60:
                self.send_response(200)
                self.wfile.write(b'OK')
            else:
                self.send_response(503)
                self.wfile.write(b'UNHEALTHY')
        else:
            self.send_response(404)
            self.wfile.write(b'Not Found')

with socketserver.TCPServer(('', PORT), HermesHandler) as httpd:
    print(f'Serving on port {PORT}')
    httpd.serve_forever()
" 2>/dev/null || echo "Failed to start Python HTTP server"
    else
        echo -e "${RED}Python3 not available, cannot start HTTP server${NC}"
        echo "Use: hermes-health-endpoint.sh status | json | metrics"
    fi
}

# 主逻辑
case "$OUTPUT_MODE" in
    status)
        output_status_human
        ;;
    json)
        output_status_json
        ;;
    metrics)
        output_metrics
        ;;
    score)
        collect_metrics
        grep "^hermes_health_score " "$METRICS_DIR/hermes_metrics.prom" | awk '{print $2}'
        ;;
    server|--server)
        start_http_server
        ;;
    --help|-h)
        echo "Usage: hermes-health-endpoint.sh [status|json|metrics|score|server]"
        echo ""
        echo "Modes:"
        echo "  status   - Human-readable status output"
        echo "  json     - JSON format status"
        echo "  metrics  - Prometheus metrics format"
        echo "  score    - Just the health score (0-100)"
        echo "  server   - Start HTTP server on port $PORT"
        ;;
    *)
        output_status_human
        ;;
esac