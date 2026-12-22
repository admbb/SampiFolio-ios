# `.sfwal` 二进制 CRDT-WAL 格式规范 (v1)

## 文件头（固定 64 字节，小端序 Little-Endian）

| 偏移 | 长度 | 字段 | 说明 |
|---|---|---|---|
| 0 | 4 | `magic` | `"SFWL"` (`[0x53, 0x46, 0x57, 0x4C]`) |
| 4 | 4 | `format_version` | `1` (`u32`) |
| 8 | 16 | `notebook_id` | 笔记本 UUID（16 字节） |
| 24 | 8 | `created_at_ms` | 创建时间戳（`i64` Unix ms） |
| 32 | 8 | `base_clock` | 本段起始 Lamport Clock（压实快照后可非零） |
| 40 | 4 | `flags` | 保留位（目前为 `0`） |
| 44 | 16 | `reserved` | 全零填充 |
| 60 | 4 | `header_crc32c` | 前 60 字节的 Castagnoli CRC32C |

## 记录帧结构（严格顺序追加）

```text
[frame_len: u32][crc32c: u32][OpHeader: 64 bytes][payload: frame_len - 64 bytes]
```

- `crc32c` 覆盖 `[OpHeader][payload]` 全部字节。
- 单帧最大上限 `16 MiB`，防止损坏长度导致 OOM。
- 读取时若末尾出现不完整帧或 CRC 不匹配，立即视为断电尾帧并安全截断至上一个合法偏移。

## `OpHeader`（固定 64 字节，小端序）

| 偏移 | 长度 | 字段 | 类型 |
|---|---|---|---|
| 0 | 16 | `device_id` | `[u8; 16]` |
| 16 | 8 | `lamport_clock` | `u64` |
| 24 | 8 | `op_id` | `u64` |
| 32 | 8 | `target_op_id` | `u64`（删改/拆分指向目标，新建为 0） |
| 40 | 16 | `page_id` | `[u8; 16]`（UUID 或短 ID 的 SHA-256 前 16B） |
| 56 | 2 | `op_kind` | `u16`（见下表） |
| 58 | 2 | `payload_encoding` | `u16`（`0` = raw binary，`1` = zigzag delta stroke） |
| 60 | 4 | `flags` | `u32`（`bit0`: TOMBSTONE） |

> 注：完整 `element_id`（16B 或字符串 ID）与 `timestamp_ms`（`i64`）存于每类 Op 的定长 payload 前缀，确保任何 `OpHeader` 严格 64 字节且天然 8 字节对齐。

## `op_kind` 枚举

| 值 | 名称 | 说明 |
|---|---|---|
| 1 | `AddStroke` | 新增笔划（ZigZag 差分压缩点集） |
| 2 | `EraseTombstone` | 墓碑删除指定元素（逻辑删除，追加写入） |
| 3 | `SplitStroke` | 局部橡皮拆分（墓碑原笔 + 追加子笔） |
| 4 | `UpsertFormula` | 新增/更新公式卡片 |
| 5 | `UpsertText` | 新增/更新文本卡片 |
| 6 | `UpsertImage` | 新增/更新图片卡片（引用 SHA-256 blob key） |
| 7 | `UpsertGraph` | 新增/更新函数图像卡片 |
| 8 | `UpsertGeoGebra` | 新增/更新 GeoGebra 卡片 |
| 9 | `UpsertTape` | 新增/更新学习遮罩带 |
| 10 | `TransformElements` | 套索平移/缩放/旋转元素变换 |
| 11 | `UpsertPage` | 新增/更新页面属性 |
| 12 | `DeletePage` | 删除页面（墓碑） |
| 13 | `ReorderPages` | 页面重排 |
| 14 | `UpdatePaper` | 修改底纸样式/密度/透明度/主题 |
| 15 | `UpdateNotebookMeta` | 修改笔记本标题/科目/画布模式 |

## CRDT 合并规则

- 每条操作拥有全局唯一全序键：`OpId = (lamport_clock, device_id, op_id)`。
- 相同 `(page_id, element_id)` 的并发更新采用 **LWW（Last-Writer-Wins）**：较大 `OpId` 胜出。
- 墓碑删除同样参与 `OpId` 比较；仅当存在严格更大 `OpId` 的更新时才会复活元素（支持 Undo 删除）。
- 重复重放与乱序到达具有**幂等性、交换律、结合律**。

## 与 Android 互通映射

- `CollabProtocol.Stamp.version` ← `lamport_clock.min(9_007_199_254_740_990)`
- `CollabProtocol.Stamp.versionNonce` ← `fnv1a_32(device_id || op_id) & 0x7FFF_FFFF`
- WebDAV 同步路径：保留既有 `blobs/<sha256>` 与 `notebooks/<id>/manifest.json`，新增 `notebooks/<id>/wal/<device_id_hex>.sfwal`。
