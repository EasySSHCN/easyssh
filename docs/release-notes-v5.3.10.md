# EasySSH v5.3.10 更新说明

发布日期：2026-12-13　versionCode：5031000

## 修复

- **鸿蒙端 WebDAV 备份文件名与安卓/桌面统一**为 `easyssh-backup.esshbak`。此前鸿蒙用 `easyssh-mobile.esshbak`，与另两端**互不可见**（真机实证：`GET /easyssh-mobile.esshbak → 404`，服务端只有安卓推的 `easyssh-backup.esshbak`），跨端"共库同步"实际不成立。
- **旧备份兼容**：鸿蒙端拉取命中 **404** 时，自动回退旧文件名 `easyssh-mobile.esshbak` 再试一次，历史备份不会成为孤儿。

## 改进

- 发布包内**已移除**调试入口：鸿蒙「填入测试 URI」按钮、长按注入手势及其多语文案。产物检索 `fillTest` / `e6dbg` 均为 **0**。

## 已知限制

- 鸿蒙端仍使用**未签名测试证书**（`EasySSH-harmony-5.3.10-unsigned-cert.hap`），AppGallery 上架所需的正式证书与 Profile 待办。
- **旧名回退仅鸿蒙端实现**：安卓/桌面从未写过旧文件名（APK 内 `easyssh-mobile` 命中 0），因此无需该分支。

## 产物与哈希（新旧对照）

| 产物 | 版本 | 大小 | SHA-256 | 状态 |
|---|---|---|---|---|
| `EasySSH-android-5.3.10.apk` | 5.3.10 (5031000) | 16,424,347 B | `3cab7c37d8bfb7cad381f89fd1fdaae011891a9b24fc1567bee8f97472e910c3` | **发布件** |
| `EasySSH-harmony-5.3.10-unsigned-cert.hap` | 5.3.10 (5031000) | 9,446,314 B | `74e3f4506133d32206bc7649169389f79a998a49006a66fcacbcd301c98763e2` | **发布件** |
| `manifest.json` | 5.3.10 | 778 B | `f51ddd160e923e1a05cafbb72aa774904f0561456fafb1a14a2ae5804b760886` | **发布件（在线）** |
| `archive-5.3.9/EasySSH-android-5.3.9.apk` | 5.3.9 | 16,424,351 B | （归档，见归档目录） | 旧件留档，**非发布件** |
| `archive-5.3.9/EasySSH-harmony-5.3.9-unsigned-cert.hap` | 5.3.9 | 10,721,842 B | `2881b70be2e8d19d38504c49bf610c09d9ac44a3afca9c320b9e7cdc02caf2c2` | 旧件留档，**非发布件** |

> **两份鸿蒙包并存的原因**：v5.3.9 的 `10,721,842 B` 是**旧件留档**（移入 `dist/release/archive-5.3.9/`，不删除、不发布）；v5.3.10 的 `9,446,314 B` 才是**唯一发布件**（含 P1 修复 + 测试入口已剔除 + 旧名回退）。`SHA256SUMS.txt` 只覆盖三件发布件（APK / HAP / manifest）。

## 清单 notes（与 manifest 逐字一致，禁止改写）

> 下列单行文本即 `manifest.json` 的 `notes` 字段全文（含标点），打包后必须 `-ceq` 全等；改文案时三处同步：本块 / `docs/it-v535b/notes-v5.3.10.txt` / 重新签名的 manifest。

```text
修复（鸿蒙端）：WebDAV 备份文件名与安卓/桌面统一为 easyssh-backup.esshbak，跨端同步不再互相看不见；鸿蒙端拉取命中 404 时自动回退旧文件名 easyssh-mobile.esshbak，历史备份不会失效——老备份不成孤儿，服务端旧文件不会自动迁移或删除，需要时可手工清理。改进：发布包内已移除「填入测试 URI」等调试入口。已知限制：鸿蒙端仍为未签名测试证书（AppGallery 上架待办）。
```
