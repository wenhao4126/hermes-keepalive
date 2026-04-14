# Hermes Keep-Alive System

**AI Agent 持续运行监控系统 - 防止智能体停滞，实现自主迭代**

## 项目概述

Hermes Keep-Alive 是一套完整的 AI Agent 监控和恢复系统，基于 Hermes Agent Framework + tmux + systemd + Obsidian 构建。

### 核心功能

| 功能 | 说明 |
|------|------|
| **停滞检测** | tmux capture-pane 监控屏幕内容变化，15分钟无变化触发停滞告警 |
| **心跳验证** | 区分"合法工作"（屏幕无变化但有心跳）和"真正停滞" |
| **渐进恢复** | Enter → 提示 → 记录 → /clear 四级恢复机制 |
| **会话持久化** | tmux-resurrect + continuum 自动保存恢复 |
| **服务守护** | systemd gateway 服务自动重启 |
| **任务记忆** | Obsidian Task Memory (RESUME/CHECKLIST/DOCS) |
| **健康监控** | HTTP 健康端点 + Prometheus metrics |
| **告警通知** | 飞书/钉钉/邮件多渠道告警 |

## 系统架构

```
┌─────────────────────────────────────────────────────────────────┐
│ Level 0: systemd (hermes-gateway)                               │
│   ExecStartPre: hermes-mesh-cleanup.sh ← 启动前清理竞态          │
│   Restart=on-failure ← 服务崩溃自动恢复                          │
├─────────────────────────────────────────────────────────────────┤
│ Level 1: tmux session (hermes-mesh)                             │
│   tmux-resurrect: 会话状态保存                                   │
│   tmux-continuum: 30s 自动保存                                   │
│   窗口: orchestrator, worker-code, worker-verify, monitor, watchdog│
├─────────────────────────────────────────────────────────────────┤
│ Level 2: watchdog window                                        │
│   每 60s 检查 tmux pane 内容                                     │
│   check_task_heartbeat(): 区分合法工作 vs 停滞                   │
│   停滞阈值: 15 cycles (15 分钟)                                  │
├─────────────────────────────────────────────────────────────────┤
│ Level 3: Obsidian Task Memory                                   │
│   RESUME.md: 任务状态、心跳、下一步                              │
│   CHECKLIST.md: 进度追踪                                         │
│   DOCS.md: 决策记录、注意事项                                     │
├─────────────────────────────────────────────────────────────────┤
│ Level 4: Keep-Alive cron (flock 锁保护)                         │
│   watchdog: 每 15m - 检测停滞                                    │
│   replayer: 每 30m - 执行恢复步骤                                │
│   escalator: 每 60m - 强制升级处理                               │
│   validator: 每 60m - 验证任务结构                               │
├─────────────────────────────────────────────────────────────────┤
│ Level 10: Observability                                         │
│   health-endpoint: HTTP :9090/status, /metrics, /health         │
│   structured-logger: JSON 格式日志                               │
│   alert-hook: 飞书/钉钉/邮件告警                                  │
└─────────────────────────────────────────────────────────────────┘
```

## 快速部署

### 前置条件

- Linux (Arch Linux / Ubuntu / Debian)
- Hermes Agent Framework 已安装
- tmux 3.0+
- Obsidian (可选，用于任务记忆)
- Python 3.8+ (健康端点)

### 部署步骤

#### 1. 克隆仓库

```bash
git clone https://github.com/wenhao4126/hermes-keepalive.git
cd hermes-keepalive
```

#### 2. 安装脚本

```bash
# 复制脚本到 ~/.hermes/bin/
mkdir -p ~/.hermes/bin
cp bin/*.sh ~/.hermes/bin/
chmod +x ~/.hermes/bin/*.sh

# 创建配置目录
mkdir -p ~/.hermes/config
cp config/alert-config.json.example ~/.hermes/config/alert-config.json
```

#### 3. 配置 systemd 服务

```bash
# 复制服务文件（修改 YOUR_USER）
sed "s/YOUR_USER/$USER/g" systemd/hermes-gateway.service.example > ~/.config/systemd/user/hermes-gateway.service

# 启用并启动服务
systemctl --user daemon-reload
systemctl --user enable hermes-gateway
systemctl --user start hermes-gateway
```

#### 4. 配置 tmux

```bash
# 安装 TPM (tmux plugin manager)
git clone https://github.com/tmux-plugins/tpm ~/.config/tmux/plugins/tpm

# 复制 tmux 配置
cp tmux/tmux.conf.example ~/.config/tmux/tmux.conf

# 安装插件 (在 tmux 中按 prefix + I)
tmux start-server
# 按 Ctrl-a + I (或 Ctrl-b + I) 安装插件
```

#### 5. 安装 Skills

```bash
# 创建 skills 目录
mkdir -p ~/.hermes/skills/productivity
mkdir -p ~/.hermes/skills/software-development

# 复制 skills
cp -r skills/keep-alive-loop ~/.hermes/skills/productivity/
cp -r skills/autoresearch-loop ~/.hermes/skills/software-development/

# 在 Hermes 中注册 skill
hermes skills install ~/.hermes/skills/productivity/keep-alive-loop
hermes skills install ~/.hermes/skills/software-development/autoresearch-loop
```

#### 6. 配置 Obsidian Task Memory (可选)

```bash
# 创建目录结构
VAULT="$HOME/Documents/Obsidian Vault"
mkdir -p "$VAULT/Tasks/Session-Resume-Workflow"

# 复制模板
cp obsidian-templates/*.md "$VAULT/Tasks/Session-Resume-Workflow/"
cp obsidian-templates/WORKFLOW-INDEX.md "$VAULT/Tasks/"
```

#### 7. 配置告警通知

编辑 `~/.hermes/config/alert-config.json`：

```json
{
    "feishu_webhook": "https://open.feishu.cn/open-apis/bot/v2/hook/YOUR_KEY",
    "alert_threshold": 40,
    "silence_minutes": 30
}
```

测试告警：

```bash
~/.hermes/bin/hermes-alert-hook.sh --test
```

#### 8. 启动整合

```bash
# 启动 Keep-Alive 整合
~/.hermes/bin/hermes-keepalive-start.sh

# 验证状态
~/.hermes/bin/hermes-watchdog.sh --status
~/.hermes/bin/hermes-health-endpoint.sh status
```

## 控制命令

### 日常操作

```bash
# 附加 tmux 会话
hmesh                          # 或: tmux attach -t hermes-mesh

# 发送目标到 orchestrator
hgoal "完成项目开发任务"

# 查看监控状态
hermes-watchdog.sh --status

# 查看健康状态
hermes-health-endpoint.sh status

# 重置停滞计数器
hermes-watchdog.sh --reset
```

### 启停控制

```bash
# 启动整合 (arm)
hermes-keepalive-start.sh

# 停止整合 (disarm)
hermes-keepalive-stop.sh

# 启动前清理
hermes-mesh-cleanup.sh --force
```

### 健康检查

```bash
# 人类可读状态
hermes-health-endpoint.sh status

# JSON 格式
hermes-health-endpoint.sh json

# Prometheus metrics
hermes-health-endpoint.sh metrics

# 启动 HTTP 服务
hermes-health-endpoint.sh server
# 端点: :9090/status, :9090/metrics, :9090/health
```

### 告警管理

```bash
# 发送测试告警
hermes-alert-hook.sh --test

# 检查异常状态
hermes-alert-hook.sh --status

# 手动触发告警检测
hermes-alert-hook.sh
```

## 云服务器部署

### 服务器要求

- CPU: 2核+
- 内存: 4GB+
- 存储: 20GB+
- 网络: 稳定互联网连接

### 部署清单

#### 1. 系统准备

```bash
# Arch Linux
sudo pacman -S tmux python git

# Ubuntu/Debian
sudo apt install tmux python3 git
```

#### 2. 安装 Hermes Agent

```bash
# 参考 Hermes 官方文档
git clone https://github.com/NousResearch/hermes-agent.git ~/.hermes/hermes-agent
cd ~/.hermes/hermes-agent
python -m venv venv
source venv/bin/activate
pip install -e .
```

#### 3. 部署 Keep-Alive

按照上方"快速部署"步骤操作。

#### 4. 配置持久运行

```bash
# 确保 systemd 用户服务在登录时启动
systemctl --user enable hermes-gateway

# 对于服务器无登录场景，使用 linger
sudo loginctl enable-linger $USER
```

#### 5. 防火墙配置

```bash
# 开放健康检查端口 (可选)
sudo ufw allow 9090/tcp comment "Hermes Health"
```

#### 6. 监控集成

Prometheus 配置示例：

```yaml
scrape_configs:
  - job_name: 'hermes-keepalive'
    static_configs:
      - targets: ['localhost:9090']
```

## 配置说明

### 环境变量

| 变量 | 默认值 | 说明 |
|------|--------|------|
| `HERMES_SESSION_NAME` | hermes-mesh | tmux 会话名称 |
| `HERMES_STALE_THRESHOLD` | 15 | 停滞阈值（周期数） |
| `HERMES_WATCHDOG_INTERVAL` | 60 | 监控间隔（秒） |
| `HERMES_HEARTBEAT_TOLERANCE` | 5 | 心跳容忍分钟数 |
| `HERMES_FLOCK_TIMEOUT` | 30 | flock 锁超时（秒） |
| `OBSIDIAN_VAULT_PATH` | ~/Documents/Obsidian Vault | Obsidian vault 路径 |
| `HERMES_DINGTALK_WEBHOOK` | - | 钉钉 webhook |
| `HERMES_FEISHU_WEBHOOK` | - | 飞书 webhook |
| `HERMES_ALERT_THRESHOLD` | 40 | 健康分数告警阈值 |

### tmux 窗口说明

| 窗口 | 用途 |
|------|------|
| orchestrator | 主控 Agent，接收目标，分配任务 |
| worker-code | 代码执行 Agent |
| worker-verify | 验证 Agent |
| monitor | 系统监控 |
| watchdog | Keep-Alive 监控（实时显示） |

## 常见问题

### Q: Watchdog 检测到停滞但 Agent 正在工作？

确保 RESUME.md 中有有效的 `Last heartbeat`：

```markdown
Last heartbeat: 2026-04-14 11:00
```

Watchdog 会区分：
- **有心跳 + 屏幕无变化** = 合法工作（不干预）
- **无心跳 + 屏幕无变化** = 真正停滞（触发恢复）

### Q: systemd 启动失败？

检查 ExecStartPre 清理脚本：

```bash
~/.hermes/bin/hermes-mesh-cleanup.sh --force
systemctl --user restart hermes-gateway
```

### Q: Cron jobs 同时执行冲突？

使用 flock wrapper：

```bash
~/.hermes/bin/hermes-keepalive-cron.sh watchdog run
```

### Q: 飞书告警不发送？

检查配置：

```bash
cat ~/.hermes/config/alert-config.json
~/.hermes/bin/hermes-alert-hook.sh --test
```

## 文件结构

```
hermes-keepalive/
├── bin/                          # 核心脚本
│   ├── hermes-watchdog.sh        # 停滞检测
│   ├── hermes-keepalive-start.sh # 整合启动
│   ├── hermes-keepalive-stop.sh  # 整合停止
│   ├── hermes-mesh-cleanup.sh    # 启动清理
│   ├── hermes-keepalive-cron.sh  # Cron wrapper (flock)
│   ├── hermes-health-endpoint.sh # 健康检查端点
│   ├── hermes-alert-hook.sh      # 告警通知
│   └── hermes-mesh.sh            # tmux 会话管理
├── config/                       # 配置模板
│   └ alert-config.json.example   # 告警配置
├── systemd/                      # systemd 服务
│   └ hermes-gateway.service.example
├── tmux/                         # tmux 配置
│   └ tmux.conf.example           # 含 resurrect/continuum
├── skills/                       # Hermes Skills
│   ├── keep-alive-loop/          # Keep-Alive skill
│   └── autoresearch-loop/        # Autoresearch skill
├── obsidian-templates/           # Obsidian 模板
│   ├── LOOP-STATE.md             # armed/disarmed 控制
│   ├── RESUME.md                 # 任务状态
│   ├── CHECKLIST.md              # 进度追踪
│   ├── DOCS.md                   # 决策记录
│   └ WORKFLOW-INDEX.md           # 任务索引
├── docs/                         # 文档
│   └ ARCHITECTURE.md             # 架构详解
│   └ DEPLOYMENT.md               # 云部署指南
└── README.md                     # 本文档
```

## 技术亮点

1. **三层防崩溃机制**: Watchdog → Replayer → Escalator 软→硬恢复梯度
2. **tmux-resurrect 深度集成**: 状态持久化，重启后恢复窗口布局和内容
3. **Hook 层解耦设计**: 监控逻辑与业务逻辑分离，易于扩展
4. **Obsidian Task Memory**: 人机协作，热更新任务状态
5. **flock 文件锁**: 防止 Cron 并发冲突
6. **心跳验证**: 区分合法工作与真正停滞，避免误干预

## 许可证

MIT License

## 作者

wenhao4126

## 参考

- [Hermes Agent Framework](https://github.com/NousResearch/hermes-agent)
- [tmux-resurrect](https://github.com/tmux-plugins/tmux-resurrect)
- [tmux-continuum](https://github.com/tmux-plugins/tmux-continuum)
- [Autoresearch (Karpathy)](https://github.com/karpathy/autoresearch)