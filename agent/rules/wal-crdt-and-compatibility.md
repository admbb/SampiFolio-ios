# 规则：二进制 CRDT-WAL 与跨端数据兼容

- `.sfwal` 文件是**严格顺序追加**的二进制增量日志，禁止原地覆写历史记录；删除、擦除、拆分、撤销均必须作为带新 `OpId` 的追加事件记录。
- 每条记录必须包含 `OpHeader`（64 字节）：`device_id (16B)`、`lamport_clock (u64)`、`op_id (u64)`、`target_op_id (u64)`、`page_id (16B)`、`element_id (16B)`、`op_kind (u16)`、`timestamp_ms (i64)`，外层带 `frame_len` 与 Castagnoli `CRC32C`。
- 全序冲突裁决键固定为 `(lamport_clock, device_id, op_id)`，满足交换律、结合律、幂等律（LWW-Element-Set + 墓碑保留）。
- 崩溃恢复遇到尾部半截帧或 CRC 校验失败时，必须安全截断损坏尾帧并保留之前所有合法 Op，禁止直接抛错丢失整本笔记。
- 跨端兼容红线（对齐 Android `sampifolio-andriod v7.24.28`）：
  - 保持 `.mathnote` v2 与 `PagedStore v2`（`meta.json` / `pages/<sha256>.json` / `media_blobs`）双向往返不丢字段。
  - `CollabProtocol` 的 `Stamp(version, versionNonce)` 与 CRDT `(lamport_clock, device_id)` 映射必须确定可逆、合法（`version <= 9007199254740990`）。
  - WebDAV 兼容既有 `blobs/<sha256>` 与 `notebooks/<id>/manifest.json`，增量 WAL 存于 `notebooks/<id>/wal/<device_id>.sfwal`。
- 字节格式详规以 [WAL 规范](../../docs/WAL_SPEC.md) 为准。
