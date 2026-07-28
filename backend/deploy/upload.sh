#!/usr/bin/env bash
# ============================================================
# Starward 后端 · 代码上传脚本（在你的 Mac 上执行）
# 用法：bash backend/deploy/upload.sh
# 说明：rsync 增量同步 backend/ 到服务器 /opt/starward/backend
#       排除本地 db/备份/缓存；.env 单独传（含密钥，走独立命令更可控）
# ============================================================
set -euo pipefail

SERVER=root@101.133.239.7
REMOTE_DIR=/opt/starward/backend
LOCAL_DIR="$(cd "$(dirname "$0")/.." && pwd)"   # backend/

echo "==> 同步代码 $LOCAL_DIR -> $SERVER:$REMOTE_DIR"
ssh "$SERVER" "mkdir -p $REMOTE_DIR"
rsync -avz --delete \
  --exclude '.env' \
  --exclude '*.db' \
  --exclude '*.db.bak*' \
  --exclude '__pycache__' \
  --exclude '.pytest_cache' \
  --exclude 'tests/' \
  "$LOCAL_DIR/" "$SERVER:$REMOTE_DIR/"

echo "==> 修正属主（rsync 以 root 上传，文件会成 root:root；服务运行用户是 starward，"
echo "    不归还属主会导致 starward 对 starward.db 无写权限、启动 create_all 直接崩溃）"
ssh "$SERVER" "chown -R starward:starward $REMOTE_DIR && chmod -R u+rwX $REMOTE_DIR" || \
  echo "⚠️  远程 chown 失败，请手动在服务器执行：chown -R starward:starward $REMOTE_DIR"

echo "==> 上传 .env（仅首次/密钥变更时需要；已存在则跳过可 Ctrl+C）"
scp "$LOCAL_DIR/.env" "$SERVER:$REMOTE_DIR/.env"
ssh "$SERVER" "chmod 600 $REMOTE_DIR/.env; chown starward:starward $REMOTE_DIR/.env 2>/dev/null || true"

echo "==> 重启服务（首次部署时该服务尚不存在，忽略报错，先跑 setup_server.sh）"
ssh "$SERVER" "systemctl restart starward 2>/dev/null && systemctl --no-pager status starward | head -5" || \
  echo "⚠️  starward 服务未安装：请先在服务器上执行 bash $REMOTE_DIR/deploy/setup_server.sh"

echo "✅ 上传完成"
