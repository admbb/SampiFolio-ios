# 规则：安全、网络与隐私

- 禁止在仓库中提交签名证书（`.p12`、`.cer`）、描述文件（`.mobileprovision`）、API Key、WebDAV 密码、局域网配对码或真实 `.sfwal` / `.mathnote` 用户笔记。
- API 密钥、WebDAV 凭据、配对 Token 一律存入 iOS `Keychain`（`SFNetwork/KeychainStore.swift`），禁止写入 `UserDefaults` 或明文日志。
- 网络传输默认遵循 ATS（HTTPS）；局域网协作（`_sampifolio._tcp` / TCP 8787）与本地 Ollama/Orca 仅在 `Info.plist` 中限定本地网络权限，并通过 `NSLocalNetworkUsageDescription` 明确告知用户。
- 局域网协作可选 AES-GCM 端到端加密，不将协作端口暴露到公网；离线 GeoGebra/Slidev 资源通过本地 `WKURLSchemeHandler` 加载，限制任意远程脚本注入。
- 外部输入校验：导入 `.mathnote` / `.sfwal` / 远端 `Change` 时必须校验 ID 字符集（`[A-Za-z0-9_-]{1,128}`）、文件 SHA-256 或 CRC32C 与帧长度上限，防止路径穿越和内存炸弹。
