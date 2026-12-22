# 任务卡：CRDT-WAL 存储与快照压实

## 范围
二进制追加日志 `.sfwal`（`device_id + lamport_clock + op_id + CRC32C`）、后台零卡顿写线程、断电尾帧截断恢复、异步快照压实 `.sfsnap`、多端无冲突归并。

## 源码入口
- Rust WAL：`rust-core/crates/sf-wal/src/{crc32c.rs, format.rs, writer.rs, reader.rs, merge.rs, compactor.rs}`
- Rust 协议：`rust-core/crates/sf-protocol/src/{crdt.rs, mathnote_v2.rs}`
- Swift 存储桥接：`ios-app/Modules/SFStorage/Sources/WALNotebookStore.swift`
- 字节规范：[WAL_SPEC.md](../../docs/WAL_SPEC.md)

## 关键约束
- 必读 [WAL 与兼容规则](../rules/wal-crdt-and-compatibility.md)。
- 禁止原地修改已写入的 WAL 记录；删除、擦除、撤销一律写入追加 Op。
- 改写编码格式前必须保持旧版本魔数/版本号识别路径。

## 验证
- 本地：`cargo test -p sf-wal -p sf-protocol --locked`（CRC32C 标准向量、尾帧截断恢复、乱序/重复 CRDT 合并、`.mathnote` v2 往返）。
