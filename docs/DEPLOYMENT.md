# Cloud Deployment Guide

## 云服务器部署指南

本指南帮助你将 Hermes Keep-Alive 部署到云服务器，实现 24/7 持续运行。

---

## 1. 服务器选择

### 推荐配置

| 项目 | 最低配置 | 推荐配置 |
|------|----------|----------|
| CPU | 2核 | 4核 |
| 内存 | 4GB | 8GB |
| 存储 | 20GB SSD | 50GB SSD |
| 网络 | 1Mbps | 5Mbps+ |

### 云服务商选择

| 服务商 | 优势 | 适用场景 |
|--------|------|----------|
| AWS | 全球覆盖，稳定性高 | 国际业务 |
| 阿里云 | 国内网络优化 | 国内业务 |
|腾讯云 | 价格优惠 | 个人项目 |
| DigitalOcean | 简单易用 | 快速部署 |

---

## 2. 系统准备

### Arch Linux

```bash
# 更新系统
sudo pacman -Syu

# 安装依赖
sudo pacman -S tmux python git curl jq

# 安装 Python pip
sudo pacman -S python-pip
```

### Ubuntu/Debian

```bash
# 更新系统
sudo apt update && sudo apt upgrade -y

# 安装依赖
sudo apt install -y tmux python3 python3-pip git curl jq

# 创建必要目录
mkdir -p ~/.hermes ~/.config/tmux ~/.config/systemd/user
```

---

## 3. 安装 Hermes Agent

### 方式 1: 官方安装

```bash
# 克隆 Hermes Agent
git clone https://github.com/NousResearch/hermes-agent.git ~/.hermes/hermes-agent

# 创建虚拟环境
cd ~/.hermes/hermes-agent
python3 -m venv venv
source venv/bin/activate

# 安装依赖
pip install -e .

# 初始化配置
hermes init
```

### 方式 2: 使用现有配置

如果你已有 Hermes 配置，从本地复制：

```bash
# 在本地机器打包
tar -czf hermes-config.tar.gz ~/.hermes/config.yaml ~/.hermes/auth.json

# 上传到服务器
scp hermes-config.tar.gz user@server:~/

# 在服务器解压
ssh user@server
tar -xzf hermes-config.tar.gz -C ~/
```

---

## 4. 部署 Keep-Alive

### 4.1 克隆项目

```bash
# 在服务器上
git clone https://github.com/wenhao4126/hermes-keepalive.git ~/hermes-keepalive
cd ~/hermes-keepalive
```

### 4.2 安装脚本

```bash
# 复制脚本
mkdir -p ~/.hermes/bin
cp bin/*.sh ~/.hermes/bin/
chmod +x ~/.hermes/bin/*.sh

# 创建配置目录
mkdir -p ~/.hermes/config
cp config/alert-config.json.example ~/.hermes/config/alert-config.json
```

### 4.3 配置 systemd

```bash
# 修改服务文件中的用户名
sed "s/YOUR_USER/$USER/g" systemd/hermes-gateway.service.example > ~/.config/systemd/user/hermes-gateway.service

# 启用 linger（服务器无登录场景）
sudo loginctl enable-linger $USER

# 加载并启动服务
systemctl --user daemon-reload
systemctl --user enable hermes-gateway
systemctl --user start hermes-gateway
```

### 4.4 配置 tmux

```bash
# 安装 TPM
git clone https://github.com/tmux-plugins/tpm ~/.config/tmux/plugins/tpm

# 复制配置
cp tmux/tmux.conf.example ~/.config/tmux/tmux.conf

# 启动 tmux 安装插件
tmux start-server
tmux new-session -d -s plugin-install
# 按 Ctrl-a + I 安装插件（需要手动操作）
# 或使用脚本：
~/.config/tmux/plugins/tpm/scripts/install_plugins
```

### 4.5 安装 Skills

```bash
mkdir -p ~/.hermes/skills/productivity
mkdir -p ~/.hermes/skills/software-development

cp -r skills/keep-alive-loop ~/.hermes/skills/productivity/
cp -r skills/autoresearch-loop ~/.hermes/skills/software-development/
```

---

## 5. 配置 Obsidian (可选)

### 方式 1: 使用 Obsidian Sync

```bash
# 创建目录
mkdir -p ~/Documents/Obsidian\ Vault/Tasks/Session-Resume-Workflow

# 复制模板
cp obsidian-templates/*.md ~/Documents/Obsidian\ Vault/Tasks/
```

### 方式 2: 使用 Git 同步

```bash
# 在 Obsidian vault 目录初始化 git
cd ~/Documents/Obsidian\ Vault
git init
git remote add origin git@github.com:yourname/obsidian-vault.git

# 定期同步
git add -A && git commit -m "sync" && git push
```

---

## 6. 配置告警

### 飞书配置

1. 在飞书群中添加自定义机器人
2. 获取 webhook URL
3. 编辑配置：

```bash
vim ~/.hermes/config/alert-config.json
```

```json
{
    "feishu_webhook": "https://open.feishu.cn/open-apis/bot/v2/hook/YOUR_KEY",
    "alert_threshold": 40,
    "silence_minutes": 30
}
```

4. 测试：

```bash
~/.hermes/bin/hermes-alert-hook.sh --test
```

---

## 7. 启动整合

```bash
# 创建 tmux 会话
~/.hermes/bin/hermes-mesh.sh

# 启动 Keep-Alive
~/.hermes/bin/hermes-keepalive-start.sh

# 验证状态
~/.hermes/bin/hermes-health-endpoint.sh status
```

---

## 8. 持久化配置

### 8.1 systemd linger

确保服务在无登录时也能运行：

```bash
sudo loginctl enable-linger $USER
```

### 8.2 tmux continuum

确认 tmux 配置：

```bash
tmux show-option -gv @continuum-save-interval  # 应显示 30
tmux show-option -gv @continuum-restore        # 应显示 on
```

### 8.3 开机自启

```bash
# systemd 服务
systemctl --user enable hermes-gateway

# 添加到 shell profile（可选）
echo 'hermes-keepalive-start.sh' >> ~/.bashrc
```

---

## 9. 网络配置

### 9.1 防火墙

```bash
# 开放健康检查端口（可选）
sudo ufw allow 9090/tcp comment "Hermes Health"

# 开放 Hermes Gateway 端口（如果需要）
sudo ufw allow 8000/tcp comment "Hermes Gateway"
```

### 9.2 反向代理（可选）

Nginx 配置示例：

```nginx
server {
    listen 80;
    server_name hermes.yourdomain.com;

    location /status {
        proxy_pass http://127.0.0.1:9090/status;
    }

    location /metrics {
        proxy_pass http://127.0.0.1:9090/metrics;
    }

    location /health {
        proxy_pass http://127.0.0.1:9090/health;
    }
}
```

---

## 10. 监控集成

### 10.1 Prometheus

配置文件 `/etc/prometheus/prometheus.yml`：

```yaml
scrape_configs:
  - job_name: 'hermes-keepalive'
    scrape_interval: 30s
    static_configs:
      - targets: ['localhost:9090']
```

### 10.2 Grafana Dashboard

导入 dashboard 或创建自定义面板，监控指标：

- `hermes_gateway_status`
- `hermes_tmux_session_status`
- `hermes_window_stale_count`
- `hermes_health_score`

---

## 11. 维护操作

### 日常检查

```bash
# 健康状态
hermes-health-endpoint.sh status

# 日志查看
tail -f /tmp/hermes-watchdog/watchdog.log

# Cron 日志
tail -f /tmp/hermes-watchdog/cron-structured.log
```

### 重启服务

```bash
# 重启 gateway
systemctl --user restart hermes-gateway

# 重启 tmux 会话
hermes-mesh-cleanup.sh --force
hermes-mesh.sh
```

### 备份配置

```bash
# 备份脚本和配置
tar -czf hermes-backup-$(date +%Y%m%d).tar.gz ~/.hermes/bin ~/.hermes/config ~/.config/tmux/tmux.conf
```

---

## 12. 故障排查

### Gateway 无法启动

```bash
# 检查日志
journalctl --user -u hermes-gateway -n 50

# 检查清理脚本
hermes-mesh-cleanup.sh --force

# 手动启动测试
cd ~/.hermes/hermes-agent
source venv/bin/activate
python -m hermes_cli.main gateway run
```

### tmux 会话丢失

```bash
# 检查 continuum 状态
tmux show-option -gv @continuum-restore

# 手动恢复
tmux resurrect restore

# 重新创建
hermes-mesh-cleanup.sh --force
hermes-mesh.sh
```

### 告警不发送

```bash
# 检查配置
cat ~/.hermes/config/alert-config.json

# 测试 webhook
curl -X POST "YOUR_WEBHOOK" -H 'Content-Type: application/json' -d '{"msg_type":"text","content":{"text":"test"}}'

# 检查静默状态
ls /tmp/hermes-alerts/
```

---

## 13. 安全建议

1. **不要暴露 Hermes Gateway 到公网**
2. **使用 VPN 或 SSH 访问**
3. **定期更新系统和依赖**
4. **配置告警阈值，及时发现问题**
5. **备份关键配置文件**

---

## 14. 成本估算

| 配置 | 月成本 (估算) |
|------|---------------|
| 2核4GB (国内) | ¥50-100 |
| 4核8GB (国内) | ¥100-200 |
| 2核4GB (海外) | $10-20 |
| 4核8GB (海外) | $20-40 |

---

## 15. 一键部署脚本

```bash
#!/bin/bash
# hermes-quick-deploy.sh

set -e

echo "=== Hermes Keep-Alive 快速部署 ==="

# 1. 安装依赖
sudo apt install -y tmux python3 python3-pip git curl jq || sudo pacman -S tmux python git curl jq

# 2. 克隆项目
git clone https://github.com/wenhao4126/hermes-keepalive.git ~/hermes-keepalive

# 3. 安装脚本
mkdir -p ~/.hermes/bin ~/.hermes/config
cp ~/hermes-keepalive/bin/*.sh ~/.hermes/bin/
chmod +x ~/.hermes/bin/*.sh
cp ~/hermes-keepalive/config/alert-config.json.example ~/.hermes/config/alert-config.json

# 4. 配置 systemd
mkdir -p ~/.config/systemd/user
sed "s/YOUR_USER/$USER/g" ~/hermes-keepalive/systemd/hermes-gateway.service.example > ~/.config/systemd/user/hermes-gateway.service
sudo loginctl enable-linger $USER
systemctl --user daemon-reload

# 5. 配置 tmux
mkdir -p ~/.config/tmux/plugins
git clone https://github.com/tmux-plugins/tpm ~/.config/tmux/plugins/tpm
cp ~/hermes-keepalive/tmux/tmux.conf.example ~/.config/tmux/tmux.conf

# 6. 安装 Obsidian 模板
mkdir -p ~/Documents/Obsidian\ Vault/Tasks/Session-Resume-Workflow
cp ~/hermes-keepalive/obsidian-templates/*.md ~/Documents/Obsidian\ Vault/Tasks/

echo "=== 部署完成 ==="
echo "下一步:"
echo "1. 编辑 ~/.hermes/config/alert-config.json 配置告警"
echo "2. 安装 Hermes Agent: git clone https://github.com/NousResearch/hermes-agent.git ~/.hermes/hermes-agent"
echo "3. 启动整合: hermes-keepalive-start.sh"
```