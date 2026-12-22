# 本地 Rust 与文档门禁

Windows PowerShell 或 Linux/macOS Bash 均可直接执行：

```bash
cargo fmt --manifest-path rust-core/Cargo.toml --check
cargo clippy --manifest-path rust-core/Cargo.toml --workspace --all-targets -- -D warnings
cargo test --manifest-path rust-core/Cargo.toml --workspace --locked
```

文档与架构门禁：

```powershell
pwsh -File ./scripts/check-agent-docs.ps1
```

```bash
bash scripts/check-architecture.sh
```

通过标准：全部命令退出码为 `0`，无 compiler/clippy warning，无 `import SwiftUI` 违规，无断链，`AGENTS.md` <= 30 行。
