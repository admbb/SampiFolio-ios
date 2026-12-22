# 任务卡：局域网协作、WebDAV 与 Android 互通

## 范围
与 Android 端 `sampifolio-andriod`（`collab-server` TCP 8787 + mDNS `_sampifolio._tcp` + AES-GCM + `ViewportSync`）以及 WebDAV 备份同步（`blobs/<sha256>` + `manifest.json` + 增量 `wal/<device_id>.sfwal`）互通。

## 源码入口
- Rust 桥接：`rust-core/crates/sf-protocol/src/{collab_bridge.rs, webdav_sync.rs, mathnote_v2.rs}`
- 网络与发现：`ios-app/Modules/SFNetwork/Sources/{LanDiscoveryService.swift, CollabWebSocketClient.swift, KeychainStore.swift}`
- 存储同步：`ios-app/Modules/SFStorage/Sources/WebDavSyncClient.swift`
- 协作 UI：`ios-app/Modules/SFCollabFeature/Sources/`

## 关键约束
- 必读 [安全与网络规则](../rules/security-and-network.md) 与 [WAL 与兼容规则](../rules/wal-crdt-and-compatibility.md)。
- 保持 `CollabProtocol` 的 `Stamp(version, versionNonce)` 与 `Change(page, kind, value)` JSON 结构兼容；`Info.plist` 中保留 `NSBonjourServices: [_sampifolio._tcp]`。

## 验证
- 本地：`cargo test -p sf-protocol --locked`。
- 跨端联调：iPad + Android 平板 + `collab-server` 同局域网入房、实时笔迹同步、断网重连合并。
