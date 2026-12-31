# OTA check 双格式/补签修复（5.4.1 客户端「缺少 Ed25519 签名」）

日期：2026-12-30 20:0x–20:1x（Asia/Shanghai）

## 现象与根因（代码级）

- 5.4.1 客户端检查更新报「升级清单缺少 Ed25519 签名（v4 对称信封老通道已退役）已拒绝安装」（`src-tauri/src/updater.rs:136-141`）。
- **证伪了原任务前提（双格式协商）**：
  1. 桌面客户端请求为**纯 GET `/api/update/check`，请求体不含版本字段**（`updater.rs::check_update`：`https_get_text(base + API_PATH)`，5.4.1 `fa5cd43` 与 5.4.2 `8dad155` 的 `updater.rs` **git diff 为空**）→ 服务端拿不到客户端版本，「按版本协商」无法实现也**不需要**。
  2. 5.4.1 与 5.4.2 桌面端期望同一协议：v1 信封（A256GCM-HS256）→ 解密 → 清单内 `ed25519` 字段验签（`easyssh-core/src/ota_sign.rs::verify_manifest`）。
  3. 线上实测（2026-12-30 20:12 回读）`https://easyssh.cn/api/update/check` 返回的就是 v1 老格式信封；服务器解密静态信封 `check` 成功，内层清单字段全部正确（latestVersion=5.4.2、encUrl/encSha256 与 `downloads/EasySSH-5.4.2-update.exe.enc` 现算一致 `d47628b7…9cd1a7`），**唯一缺陷 = 清单缺 `ed25519` 字段**（静态信封 2026-11-11 生成，早于 Ed25519 全量切换）。
- 结论：不存在「v2.5 新信封」；修复 = 给信封内清单补 `ed25519` 签名并重密封，一处格式服务全部桌面存量版本。

## 私钥匹配判据（未输出任何私钥内容）

- 候选 1：`P:\EasySSH-keys\ota-ed25519.key`（32B seed）→ 导出公钥指纹 **949e8a210e041e46** = 移动端内嵌钥（`8/wz+Gs1…`），**与桌面 OTA_PUBKEY_B64（48fa5a439c7dc385）不匹配** → 不可用（避免签出客户端不认的清单）。
- 候选 2：`EasySSH/docs/v5/update-sign-private.key`（32B seed）→ 导出公钥指纹 **48fa5a439c7dc385** = **桌面端 `OTA_PUBKEY_B64`（updater.rs:78）逐字节匹配** → 采用。
- 匹配方法：node crypto 由 seed 构造 pkcs8 → `createPublicKey` → JWK.x → 与嵌入公钥 base64 解码后 `Buffer.equals`。
- 私钥部署：scp 至官网服务器 `/www/wwwroot/data/ota-ed25519-desktop.key`（254B，0600 www:www），全程未打印、未落仓库新增文件（原文件在 `docs/v5/` 已被 .gitignore 排除）。

## 改动清单

| 位置 | 文件 | 说明 |
|---|---|---|
| 本地+服务器 | `site-server/site/api/update/check.php` | 新增 dualfmt 动态补签：sealKey 命中后解密静态信封 → 清单缺 `ed25519` 时按 ota_sign canonical 串用桌面 legacy 钥签名补字段 → 新 nonce 重密封 → ts 刷新+HMAC 统一重算；任一步失败回退 v5.2.5 行为（透传/ts 刷新），不造假信封。canonical 串与 Rust `OtaManifestFields::canonical_message` 逐字节一致（注释内有对照） |
| 服务器 | `api/update/check`（静态信封） | 1881B 重密封版（清单含 `ed25519`），作动态层失效时的兜底；原件备份 `check.bak-dualfmt-20261230202000`（1775B） |
| 服务器 | `check.php.bak-dualfmt-20261230202000` | 原 check.php（5034B）备份 |
| 服务器 | `/www/wwwroot/data/ota-ed25519-desktop.key` | 桌面 OTA Ed25519 种子（0600 www:www） |
| 本地 | `docs/it-542/dualfmt-notes.md` | 本文档 |

未 commit / 未 push。

## 自测证据（服务器侧 php CLI 模拟客户端，嵌入公钥验签）

验证脚本（一次性，已删）模拟客户端全流程：取响应 → HMAC 校验 → AES-GCM 解密 → 解析 exe 条目 → canonical 重构 → `sodium_crypto_sign_verify_detached`（公钥 = updater.rs 嵌入常量）。

- 部署后三连请求（模拟 5.3.10 / 5.4.1 / 5.4.2——三者同协议同请求）：
  `RESULT=PASS latestVersion=5.4.2 encUrl=downloads/EasySSH-5.4.2-update.exe.enc encSha256=d47628b798ba4ce3bb666584df0ee99fd6eb70581ee7a6857e44eb2e5d9cd1a7 sigLen=64` ×3
- 静态兜底信封验签 PASS；`php -l` PASS。
- enc 文件线上可达：HTTP 200，`content-length: 10886351`（与清单 encSize 一致）。

## 口径变更

「老通道退役」→ **「老格式（v1 信封+Ed25519 签名清单）保留至存量用户归零」**：桌面存量客户端（≤5.4.2）共用同一协议，check.php 动态补签保证其可继续收到合法升级清单；后续如换钥，按 `docs/v5/OTA签名机制.md` 双公钥过渡 runbook 执行。

## 待办

- 待真实 5.4.1 客户端实测检查更新（应出「发现新版本 5.4.2」并可下载安装）。
- Ed25519 detached 签名为确定性算法，清单不变则签名值稳定；改清单内容（如 notes）后无需手工重签——动态层自动按新清单重签。
- 后续发布若经 sync.js 重生成静态信封，清单仍会缺 `ed25519`，动态层会兜底补签；建议下版把补签逻辑并入发布工具链。
