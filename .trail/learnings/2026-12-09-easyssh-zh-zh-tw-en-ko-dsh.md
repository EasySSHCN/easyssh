---
title: EasySSH 语言集权威口径：zh/zh-TW/en/ko，de/fr 已废弃
author: DSH
date: 2026-12-09
branch: main
id: l-e0b85636
scope: repo
status: active
src: agent
touches:
  - harmony/entry/src/main/ets/common/i18n.ets
  - harmony/entry/src/main/resources/rawfile/nterm/index.html
  - harmony/entry/src/main/resources/rawfile/terminal/index.html
  - ui/assets/i18n-dict.js
  - ui/index.html
---

## Decided
EasySSH 产品语言集权威口径：桌面端与鸿蒙端统一为 **zh / zh-TW / en / ko**（桌面四语独立字典；鸿蒙三语 zh/en/ko，zh 兼作繁体回退）。裁决自 2026-12-09 会话：鸿蒙工作树 2026-12-04 0:39 的 ko 迁移（未提交）是对齐桌面的正确动作，保留并以此为准，禁止任何会话以"恢复 de/fr"为由回滚该迁移。

## 依据
- 桌面端 ui/assets/i18n-dict.js 自 v5.2.5（commit a08c6e6，2026-11-22，已提交入库、不在未提交集）语言集即 zh-CN/zh-TW/en/ko，语言选择器（ui/index.html）无 de/fr——已发布产品的既成事实。
- 鸿蒙 harmony/entry/src/main/ets/common/i18n.ets 与 rawfile/nterm、rawfile/terminal 两 Web 层的 WEB_DICT 在工作树中已同步为 zh/en/ko（KO 为完整人工翻译），并有 ui-lang.ets（UiLangProxy javaScriptProxy）桥接。
- 需求池条目 R-20261203-001 detail 中"en/de/fr/zh 110 键""de/fr 全语言包镜像+系统级截图"是 2026-12-03 17:20 前的过期口径（当时鸿蒙波次误用了 de/fr，与桌面不同步），其 de/fr 剩余项自 12-04 起废弃；该条目状态回写"已开发未发布"时须在 note 中记录此口径变更。

## Watch out
- reqpool/requirements-pool.json 中 R-20261203-001 的 detail 文本仍写 de/fr——读池时以本学习为准，勿照池文恢复 de/fr。
- 任何新增 UI 文案（桌面/鸿蒙 ArkTS/rawfile Web 层）必须四语（桌面）/三语（鸿蒙）字典齐套，缺 ko 键=门禁不过。
