# ADR-003：采用二进制 CRDT-WAL 作为本地存储并兼容 Android 生态

## 状态
已采纳（2026-12-23）

## 背景
Android 端目前使用 `PagedStore v2` JSON 分页快照，适合低频整页提交，但高频手写每秒产生大量小变更；直接每笔重写 JSON 会带来序列化抖动和 I/O 尖峰，且不利于未来多设备离线并发合并。

## 决策
- iPadOS 本地主存储改为纯顺序追加的二进制 `.sfwal` 日志，每条 Op 携带 `device_id + lamport_clock + op_id + CRC32C`，删改一律以墓碑或新版本 Op 追加。
- 超过阈值时后台线程压实为 `.sfsnap` 快照并轮转旧日志。
- 在 `sf-protocol` 中维护与 Android `.mathnote` v2 / `PagedStore v2` / `CollabProtocol` / `WebDAV` 的确定性双向桥接，避免推倒重写 Android 存储格式。

## 后果
- 本地保存变为极低开销顺序追加（后台线程批量落盘，零卡顿、断电可截断恢复）。
- 未来与 Android、局域网协作及 WebDAV 增量合并天然无冲突。
