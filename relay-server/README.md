# SampiFolio Relay Server

独立局域网/公网高性能中继服务，支持 20–200 人同时扫码观看实时板书与笔迹，并提供 Docker 与 Windows 单文件 `.exe` 交付。

## 部署边界

独立服务只提供明文 HTTP/WS，默认仅本机访问。公网使用时在同机配置 HTTPS/WSS 反向代理，转发 /ws 和 / 的 WebSocket 升级请求，保留原始 Host（含非默认端口）及 Origin。禁止直接公开 8787，代理日志应排除查询串及认证头。浏览器携带 Origin 时必须与 Host 匹配，原生客户端允许省略 Origin。

先升级中继，再升级 iPad。新版外部房间链接使用 #t= 片段，查看器通过 X-View-Token 读取页面。旧版 ?t= 链接仍可用。仅在可信局域网内才可显式开放明文端口，Docker 可将端口映射的 127.0.0.1 换成指定内网地址。

## Docker 快速启动（Linux / NAS）

```bash
docker compose up -d --build
```

默认监听端口 `8787`，健康检查地址：`http://127.0.0.1:8787/healthz`。

## Windows 单文件 `.exe` 启动

1. 从 Release 下载 `sampifolio-relay.exe`（或本机执行 `cargo build --release`）。
2. 若需局域网其他设备访问，以管理员身份运行 PowerShell 放行防火墙端口：

```powershell
New-NetFirewallRule -DisplayName "SampiFolio Relay 8787" -Direction Inbound -Protocol TCP -LocalPort 8787 -Action Allow
```

3. 在可信局域网运行 `.\sampifolio-relay.exe --bind 0.0.0.0`，终端会自动打印 iPad 中继地址 `ws://<LAN_IP>:8787/` 与浏览器测试地址 `http://<LAN_IP>:8787/r/123456`。
