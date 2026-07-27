#!/usr/bin/env bash
# ============================================================
# Starward 后端 · 服务器初始化脚本（在服务器上以 root 执行一次）
# 适用：Ubuntu 24.04 LTS（22.04 亦可）
# 前置：已用 upload.sh 把代码传到 /opt/starward/backend
# 用法：bash /opt/starward/backend/deploy/setup_server.sh
# ============================================================
set -euo pipefail

APP_DIR=/opt/starward
BACKEND_DIR=$APP_DIR/backend
VENV=$APP_DIR/venv

echo "==> 1/6 安装系统依赖"
apt-get update -y
apt-get install -y python3 python3-venv python3-pip nginx

echo "==> 2/6 创建运行用户 starward（无登录 shell）"
id -u starward &>/dev/null || useradd --system --create-home --shell /usr/sbin/nologin starward

echo "==> 3/6 创建 venv 并安装依赖"
python3 -m venv "$VENV"
"$VENV/bin/pip" install --upgrade pip
"$VENV/bin/pip" install -r "$BACKEND_DIR/requirements.txt"

echo "==> 4/6 权限收口（.env 与 db 仅 starward 可读）"
chown -R starward:starward "$APP_DIR"
[ -f "$BACKEND_DIR/.env" ] && chmod 600 "$BACKEND_DIR/.env" || echo "⚠️  未发现 .env，记得单独上传！"

echo "==> 5/6 安装 systemd 服务 + Nginx 站点"
cp "$BACKEND_DIR/deploy/starward.service" /etc/systemd/system/starward.service
systemctl daemon-reload
systemctl enable --now starward

cp "$BACKEND_DIR/deploy/nginx-starward.conf" /etc/nginx/sites-available/starward
ln -sf /etc/nginx/sites-available/starward /etc/nginx/sites-enabled/starward
rm -f /etc/nginx/sites-enabled/default
nginx -t && systemctl reload nginx

echo "==> 6/6 防火墙（只开 22/80/443）+ 每日 SQLite 备份"
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

mkdir -p $APP_DIR/backups
cat > /etc/cron.daily/starward-backup <<'EOF'
#!/bin/sh
cp /opt/starward/backend/starward.db /opt/starward/backups/starward-$(date +%Y%m%d).db 2>/dev/null
# 只保留最近 14 天
find /opt/starward/backups -name 'starward-*.db' -mtime +14 -delete
EOF
chmod +x /etc/cron.daily/starward-backup

echo ""
echo "✅ 完成。自检："
sleep 2
systemctl --no-pager -l status starward | head -8
echo ""
curl -s -o /dev/null -w "本机直连 uvicorn: HTTP %{http_code}\n" http://127.0.0.1:8000/health || true
curl -s -o /dev/null -w "经 Nginx 反代:   HTTP %{http_code}\n" http://127.0.0.1/health || true
