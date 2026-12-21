# app

> 功能与架构文档：只写这个模块做什么、怎么组成，不写代码细节。格式与状态见 `doc/features/README.md`。

## 待规划

### 独立备份插件与强制多账号
<!-- feature:app-f1 status=done h=6dbdbe2ee7 date=2026-12-20 impl=plugin%2Fplugin.py%3A%3Arun -->
> <!--feature-badge--> 🟢 **已持久化** · `app-f1` · 2026-12-20

由 OmniVault 统一管理同步，插件枚举并核对账号，分账号保存数据和进度。

### 官方插件原生运行
<!-- feature:app-f2 status=done h=aa6b169eab date=2026-12-20 impl=plugin%2Fsrc%2Fmain.rs%3A%3Arun -->
> <!--feature-badge--> 🟢 **已持久化** · `app-f2` · 2026-12-20

官方插件使用独立 Rust 可执行文件，无需 Python。保持多账号校验及第三方跨语言兼容。
