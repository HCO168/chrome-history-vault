# Chrome History Vault 待办

产品待办的唯一来源。AI 用 `vibedoc todo add <backlog|doing|testing> <内容>` 或直接编辑；用看板或 `vibedoc todo move <来源> <编号> <目标>` 推进状态。移到 `done` 时还需填写 `--evidence "验证结果或记录路径"`，完成记录留在本文。

## Backlog

- [审查 2026-12-10][高] 自更新不验证发布者：`Sources/HistoryVault/Updater.swift:182-190` 没有校验文件就跳过校验；`:208` 的 `codesign --verify` 对临时签名不证明来源；`:209` 去掉隔离属性；`:126` 下载一律带 `gh` 令牌。建议：校验和改为必需，校验签名 Team ID 或内置公钥，只在 401/404 时带令牌。工作量小到中。
- [审查 2026-12-10][低] `VERSION` 是 1.1.0 而标签 `v1.2.0` 在未合并分支上。
- [审查 2026-12-10][复用] Chrome 历史读取与 `omnivault-source-browser-history` 各写一遍，按 omnivault 路线图收敛。

## In Progress

## Under Test

## Done
