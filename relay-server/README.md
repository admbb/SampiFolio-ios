# SampiFolio Relay Server

独立局域网/公网高性能中继服务，支持 20–200 人同时扫码观看实时板书与笔迹，并提供 Docker 与 Windows 单文件 `.exe` 交付。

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

3. 双击 `sampifolio-relay.exe` 启动，终端会自动打印 iPad 中继地址 `ws://<LAN_IP>:8787/` 与浏览器测试地址 `http://<LAN_IP>:8787/r/123456`。
