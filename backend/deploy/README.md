# Starward 后端部署（阿里云 101.133.239.7 · Ubuntu 24.04）

架构：`手机 App → Nginx(:80) → uvicorn(127.0.0.1:8000, systemd 托管) → SQLite + .env`

## 首次部署（三步）

```bash
# ① Mac：上传代码 + .env（首次会提示接受服务器指纹，输入服务器 root 密码）
bash backend/deploy/upload.sh

# ② 服务器：初始化（装依赖 / venv / systemd / Nginx / 防火墙 / 每日备份）
ssh root@101.133.239.7
bash /opt/starward/backend/deploy/setup_server.sh

# ③ Mac：公网验证
curl http://101.133.239.7/health        # 期望 200
```

然后把 App 指向公网后端：`harmonyos/entry/src/main/ets/data/http.ts`
`API_BASE_URL = 'http://101.133.239.7'`（走 Nginx 80，不要带 :8000）。

## 日常更新代码

```bash
bash backend/deploy/upload.sh   # rsync 增量 + 自动 systemctl restart starward
```

## 常用运维命令（服务器上）

```bash
systemctl status starward            # 服务状态
journalctl -u starward -f            # 实时日志（「触发定向重拆」等日志在这里看）
journalctl -u starward --since today # 今日日志
systemctl restart starward           # 重启
nginx -t && systemctl reload nginx   # 改 Nginx 配置后
ls /opt/starward/backups/            # 每日 SQLite 备份（保留 14 天）
```

## 关键注意点

- **阿里云安全组**：控制台里也要放行 22/80/443（ufw 和安全组是两道门，都要开）。8000 端口**不要**在安全组开放。
- **.env 永不进 git**；服务器上权限 600、属主 starward。
- **SSE**：`/api/chat/stream` 在 Nginx 里单独 `proxy_buffering off`，已配好；若流式变"一次性吐出"先查这里。
- **数据库**：uvicorn 单 worker（SQLite 不适合多进程并发写），MVP 阶段足够。
- **日后加域名 + HTTPS**：备案通过后 `apt install certbot python3-certbot-nginx && certbot --nginx -d 你的域名`，再把 App 的 `API_BASE_URL` 换成 `https://域名`。
