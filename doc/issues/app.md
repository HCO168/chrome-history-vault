# app

> 问题与改进：「## 缺陷」记哪里坏了，「## 改进」记能做得更好但不算新功能的地方。格式与状态见 `doc/issues/README.md`。

## 缺陷

### 自更新不验证发布者
<!-- issue:app-i1 status=new date=2026-12-12 -->
> <!--issue-badge--> ⚪ **新提出** · `app-i1` · 2026-12-12

严重程度：高。自更新不验证发布者：`Sources/HistoryVault/Updater.swift:182-190` 没有校验文件就跳过校验；`:208` 的 `codesign --verify` 对临时签名不证明来源；`:209` 去掉隔离属性；`:126` 下载一律带 `gh` 令牌。建议：校验和改为必需，校验签名 Team ID 或内置公钥，只在 401/404 时带令牌。工作量小到中。

来源：2026-12-10 跨项目只读审查，行号以当时的 `dev` 为准，运行时后果未实测。

## 改进

### VERSION 与标签不一致
<!-- issue:app-i2 status=new date=2026-12-12 -->
> <!--issue-badge--> ⚪ **新提出** · `app-i2` · 2026-12-12

严重程度：低。`VERSION` 是 1.1.0 而标签 `v1.2.0` 在未合并分支上。

来源：2026-12-10 跨项目只读审查，行号以当时的 `dev` 为准，运行时后果未实测。

### Chrome 历史读取与 omnivault 重复
<!-- issue:app-i3 status=new date=2026-12-12 -->
> <!--issue-badge--> ⚪ **新提出** · `app-i3` · 2026-12-12

复用机会。Chrome 历史读取与 `omnivault-source-browser-history` 各写一遍，按 omnivault 路线图收敛。

来源：2026-12-10 跨项目只读审查，行号以当时的 `dev` 为准，运行时后果未实测。
