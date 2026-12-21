## time: 2026-12-20 22:11:39 PST | role: native-plugin-developer | branch: codex/official-rust-1221

### 变更内容

按要求将官方插件迁至独立 Rust 程序，无需 Python，继续强制多账号。按浏览器和用户资料分隔，保留旧库导入、独立游标和访问编号重用处理，内置 SQLite。

### 影响范围

插件 1.1.0 保留协议 v1 和原来源 ID，现有安装通过宿主手动更新，无数据库迁移。

### 文档

更新 README.md 和功能条目。

### 验证

macOS arm64 原生构建、Clippy 严格检查和空 PATH 模拟账号跨仓验收通过。未验证其他平台或真实用户数据。
