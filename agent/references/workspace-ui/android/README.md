# SampiFolio 功能对照
打开 index.html 浏览。audit.md 可直接给开发 Agent，tasks.csv 用于分工。源码定位保留固定版本路径。网页可填写 Forgejo 服务地址恢复跳转。
## 协议复测
使用独立 iPad 仓库副本 4c92029 或 24c952b。将 probes/parity.rs 复制到 rust-core/crates/sf-protocol/examples/parity.rs（按需新建 examples 目录）。在 rust-core 下运行以下命令，最后的路径换为解压后的绝对路径。
```sh
cargo test --offline --locked -p sf-protocol
cargo run --offline --quiet --locked -p sf-protocol --example parity -- /path/to/probes/compact.in.json
```
逐一更换 *.in.json，按 JSON 结构比对 *.out.json。size 的预期实际输出记录在 size.error.txt。探针打印协议错误后仍正常结束，不能只用退出码判断。样本仅含合成数据。
