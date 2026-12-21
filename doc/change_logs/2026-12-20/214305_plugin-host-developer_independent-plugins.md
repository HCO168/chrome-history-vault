## time: 2026-12-20 21:43:05 PST | role: plugin-host-developer | branch: codex/vault-plugins-1221

### 变更内容

用户要求由 OmniVault 统一管理独立插件，强制支持多账号。

在 OmniVault 的来源页安装本仓库的 `plugin/`，无需启动旧版 App。插件自动识别各浏览器资料并只读导入旧 Archive.sqlite，保留原归档。每份资料可以单独备份和停用。需要 Python 3.9 或以上版本。以下独立 App 说明保留供旧版用户使用。

### 影响范围

本地插件与分账号归档，保留旧数据，无服务器部署或数据库迁移。

### 文档

README.md、doc/features/app.md。

### 验证

跨仓库模拟测试覆盖多资料、旧归档独有账号、去重、跳过旧库和编号重用。未用真实私人资料验收。
