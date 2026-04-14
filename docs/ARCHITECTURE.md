# Architecture Overview

## 系统架构详解

Hermes Keep-Alive 采用 5 层 + 1 可观测性层的架构设计，每层负责不同的职责，形成完整的防护体系。

## 架构层次

### Level 0: systemd (Service Guardian)

**职责**: 服务级别的持久化和重启

```ini
[Service]
ExecStartPre=/home/user/.hermes/bin/hermes-mesh-cleanup.sh --force
Restart=on-failure
RestartSec=30
```

**关键设计**:
- `ExecStartPre`: 解决 systemd 与 tmux 的启动竞态条件
- `Restart=on-failure`: 服务崩溃自动重启
- `KillMode=mixed`: 保证进程清理干净

**触发条件**:
- Python 进程崩溃
- OOM 被杀
- 网络异常导致服务停止

---

### Level 1: tmux Session (Session Persistence)

**职责**: 会话级别的持久化

**组件**:
- `tmux-resurrect`: 保存/恢复会话状态
- `tmux-continuum`: 30秒自动保存

**窗口布局**:
```
hermes-mesh session
├── orchestrator (主控 Agent)
├── worker-code (代码执行)
├── worker-verify (验证)
├── monitor (系统监控)
└── watchdog (Keep-Alive 监控)
```

**关键设计**:
- 所有 Agent 进程在 tmux 窗口内运行
- SSH 断开后会话保持
- 重启后自动恢复窗口布局和 pane 内容

---

### Level 2: Watchdog (Stall Detection)

**职责**: 进程级别的停滞检测和恢复

**核心逻辑**:
```
每 60 秒:
  1. capture-pane -p 获取窗口内容
  2. 与上次内容比较
  3. 无变化 → 检查 heartbeat
     - 有 heartbeat → 合法工作，不干预
     - 无 heartbeat → 停滞计数 +1
  4. 停滞 ≥ 15 cycles → 触发恢复
```

**恢复梯度**:
| Cycle | Action |
|-------|--------|
| 15 | 发送 Enter（轻触唤醒） |
| 20 | 发送提示"请继续执行任务" |
| 30 | 写入 WATCHDOG.md 到 Obsidian |
| 45 | 执行 /clear + 重新开始 |

**关键设计**:
- `check_task_heartbeat()`: 区分合法工作 vs 停滞
- 避免打断长时间合法操作（如 5分钟代码生成）

---

### Level 3: Obsidian Task Memory (State Persistence)

**职责**: 任务级别的状态持久化

**文件结构**:
```
Tasks/
├── Session-Resume-Workflow/
│   ├── LOOP-STATE.md    # armed/disarmed 控制
│   ├── TEMPLATE.md      # 新任务模板
│   └── WORKFLOW-INDEX.md # 任务索引
├── <task-name>/
│   ├── RESUME.md        # 状态、心跳、下一步
│   ├── CHECKLIST.md     # 进度追踪
│   ├── DOCS.md          # 决策记录
│   └── WATCHDOG.md      # 停滞告警（自动生成）
```

**RESUME.md 必需字段**:
```markdown
Current status: active
Last heartbeat: 2026-04-14 11:00
Next action: 执行步骤 3
```

**关键设计**:
- 心跳时间判断合法性
- 人可介入修改状态
- 跨会话任务记忆

---

### Level 4: Keep-Alive Cron (Scheduled Recovery)

**职责**: 定时检查和恢复

**Jobs**:
| Job | Interval | Action |
|-----|----------|--------|
| watchdog | 15m | 检测停滞，写 WATCHDOG.md |
| replayer | 30m | 执行一个恢复步骤 |
| escalator | 60m | 强制升级处理 |
| validator | 60m | 验证 Obsidian 结构 |
| smoke-test | 360m | 系统健康检查 |

**关键设计**:
- `flock` 文件锁防止并发冲突
- 检查 `LOOP-STATE.md` state 字段决定是否执行
- 结构化 JSON 日志

---

### Level 10: Observability (Monitoring)

**职责**: 可观测性和告警

**组件**:
| Component | Function |
|-----------|----------|
| health-endpoint | HTTP :9090/status, /metrics, /health |
| structured-logger | JSON 格式日志 |
| alert-hook | 飞书/钉钉/邮件告警 |

**健康分数计算**:
```
Score = Gateway(30) + tmux(20) + Windows(50) + Loop(10) - Stale/3
```

**告警触发条件**:
- Gateway 服务停止
- tmux 会话丢失
- 窗口停滞 ≥ 20 cycles
- 健康分数 < 40
- 静默时间 30 分钟（防止风暴）

---

## 数据流

```
┌─────────────┐     ┌─────────────┐     ┌─────────────┐
│   User      │────▶│  Orchestrator│────▶│ Worker-Code │
│  (Message)  │     │   (Hermes)   │     │   (Agent)   │
└─────────────┘     └─────────────┘     └─────────────┘
                          │                    │
                          ▼                    ▼
                    ┌─────────────┐     ┌─────────────┐
                    │   Watchdog  │◀────│  Obsidian   │
                    │  (Monitor)  │     │   Memory    │
                    └─────────────┘     └─────────────┘
                          │                    │
                          ▼                    │
                    ┌─────────────┐           │
                    │  Cron Jobs  │◀──────────│
                    │ (Recovery)  │           │
                    └─────────────┘           │
                          │                    │
                          ▼                    ▼
                    ┌─────────────┐     ┌─────────────┐
                    │   Health    │     │   Alert     │
                    │  Endpoint   │     │   Hook      │
                    └─────────────┘     └─────────────┘
```

---

## 防护矩阵

| 故障类型 | 检测层 | 恢复层 | 恢复时间 |
|----------|--------|--------|----------|
| 服务崩溃 | systemd | Restart=on-failure | 30s |
| SSH 断开 | tmux | Session 保持 | 0s |
| Agent 卡住 | watchdog | Enter/Prompt | 15m |
| 长时间停滞 | cron(escalator) | 强制重启 | 60m |
| 状态丢失 | Obsidian | RESUME.md | 跨会话 |
| 健康异常 | health-endpoint | 告警通知 | 实时 |

---

## 扩展设计

### 添加新监控维度

1. 创建 hook 脚本: `~/.hermes/hooks/memory-check.sh`
2. 在 watchdog 中添加调用
3. 配置告警阈值

### 添加新恢复策略

1. 编辑 `hermes-keepalive-cron.sh`
2. 在 `run_with_lock()` 中添加 case
3. 配置 cron job

### 添加新告警渠道

1. 编辑 `hermes-alert-hook.sh`
2. 添加 `send_xxx()` 函数
3. 在配置文件中添加 webhook