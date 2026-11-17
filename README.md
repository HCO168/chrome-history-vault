# Chrome 历史归档

在 macOS 上长期保留 Chrome 仍可读取的访问记录。打开 App 即可搜索历史、按 Chrome 用户资料筛选，或导出给电子表格和其他工具。整个归档流程在本机运行，无需账号、浏览器扩展或云服务。

## 安装和使用

1. 从 [GitHub Releases](https://github.com/HCO168/chrome-history-vault/releases/latest) 下载 `ChromeHistoryVault-1.0.0-macOS-universal.zip`，解压后将 `Chrome History Vault.app` 拖到「应用程序」。支持 macOS 13 或更新版本、Apple 芯片与 Intel。
2. 打开 App，点击「开始本机归档」。首次运行会导入默认 Chrome 数据目录下各个用户资料的现存访问记录。
3. 如需在每次登录后继续归档，首次运行时勾选「登录这台 Mac 时自动启动」，也可之后从「归档选项」开启。若系统要求批准，在「系统设置 → 通用 → 登录项」中检查状态。
4. App 运行时每 15 分钟检查一次。关闭窗口后仍可通过菜单栏里的归档图标操作。点「立即归档」可以手动检查。

Release 中的 App 使用临时签名，尚未获得 Apple 公证。GitHub 下载的副本可能被 Gatekeeper 拦截。可以按下文从源码在本机构建 App。应用不要求修改系统安全设置。

## 数据和备份

数据位于 `~/Library/Application Support/Chrome History Vault/`。点击「归档选项 → 在访达中打开归档文件夹」可直达。

| 文件 | 内容 |
| --- | --- |
| `Archive.sqlite` | 独立的累计归档。每次访问一条，重新扫描会按用户资料、访问 ID、时间和网址去重 |
| `Snapshots/<UTC 日期>/Chrome/<用户资料>/History.sqlite` | 当天首次成功备份时 Chrome 原始数据库的 SQLite 快照 |
| `Snapshots/<UTC 日期>/Archive.sqlite` | 当天首次成功归档后的累计 SQLite 快照 |
| 任意自选位置的 CSV | 从 App 的「归档选项 → 导出全部 CSV…」导出。包含资料名、网址、标题和 UTC 微秒时间，带 UTF-8 BOM |

原始快照使用 SQLite 在线备份接口兼容 Chrome 正在写入的数据库。Chrome 清理历史后，已归档的记录仍然保留。快照不会自动删除，长期使用会占用更多磁盘空间。更换硬盘或迁移电脑前，可在退出 App 后把整个归档文件夹备份到自己控制的位置。迁移时将文件夹复制到新 Mac 的相同位置，再打开 App。

归档只覆盖该 Mac 默认 Google Chrome 数据目录里存在且可读取的访问记录。已移除、未落盘的无痕访问、仅在其他设备或 Google「我的活动」中存在的数据，都无法从该目录补回。Mac 睡眠、关机或 App 退出期间没有定时检查，App 下一次运行时会补抓 Chrome 仍保有的记录。App 对 Chrome 历史数据库执行只读操作。日常归档和 CSV 含有完整网址及标题，请将它们保存在自己控制的目录中。

## 从源码构建

需要 Xcode 或 Command Line Tools，其 Swift 版本至少为 5.9。项目没有第三方依赖。

```bash
swift test
./scripts/package.sh
```

`dist/` 中包含通用版 `.app`、Release ZIP 和 SHA-256 校验文件。通过脚本本机生成的 App 可直接从 `dist/` 打开，或复制到「应用程序」使用。
