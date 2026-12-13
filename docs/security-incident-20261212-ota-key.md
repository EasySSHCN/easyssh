# 安全事件记录：OTA Ed25519 私钥进入公开仓库（2026-12-12）

## 一、事实（可复算）

| 项 | 证据 |
|---|---|
| 泄露文件 | `keys/ota-ed25519.key`，44 字符 base64 → 解码 **32 字节 = Ed25519 私钥种子** |
| 引入提交 | `781bca9`（release: v5.3.2，2026-12-10 15:03:55） |
| 远端状态 | `git ls-remote gitee` → `refs/heads/main` / `v4-dev` / `v5-dev` **HEAD 均 = 781bca9** |
| 公开可达 | Gitee 仓库页面可访问；`raw` 直链可取到该文件（HTTP 200） |
| 影响面 | **私钥已视为永久泄露**（即使后续清史，Gitee raw 存在缓存/按旧 SHA 可能长期可取） |
| 当前可利用性 | **高（已实现但有窗口期）**：旧客户端内嵌的 `OTA_PUBKEY_B64` 与旧私钥配对（旧公钥 `dCXX0unDhXX380iOBX3F3QJwbNX/MO2ZrbXWgmRrAOY=`、指纹 `3d71771fd557cf43`）→ 掌握旧私钥者可对**当时已发行客户端**伪造通过验签的更新包。轮换后（新公钥指纹 `949e8a210e041e46`）旧私钥对已升级客户端失效 |

## 二、处置顺序（按 LEAD 裁定）

1. **先轮换**：生成新 Ed25519 种子（新私钥不入库、不进历史），导出新公钥 base64；正反验签自测（正确签名→通过；篡改 payload/签名→拒绝）。
2. **再清史**：`git filter-branch --index-filter 'git rm --cached --ignore-unmatch keys/ota-ed25519.key' -- --all`（已备份 bundle：`dist/bak/git-backup/EasySSH-pre-filter-*.bundle`）→ force push 三支 → 复核远端 `ls-remote` 与 raw 直链。
3. **作废记录**：本文件 + `docs/RELEASE-KEY.md` 记录旧钥作废时间与新钥指纹；发布 notes 明示"OTA 密钥已于 2026-12-12 轮换"。
4. **复查 fork/镜像**：Gitee 上如存在 fork，旧钥同样可取 → 按永久泄露处理，不依赖清理结果。

## 三、根因

- 仓库 `.gitignore` 早期未覆盖 `keys/*.key`；
- 发布脚本以"仓库内文件"为默认私钥路径（`-KeyFile` 默认 `keys/ota-ed25519.key`），便利压过了密钥卫生；
- 无 pre-commit 守卫（缺"密钥类文件名/内容特征"扫描）。

## 四、防复发

1. `.gitignore` 覆盖 `keys/*.key|*.jks|*.p12|*.credentials.txt`（已做）；
2. 发布私钥只从**环境变量或仓库外路径**读取，脚本默认值改为空并强制显式指定；
3. 新增 pre-commit/CI 守卫：命中 `BEGIN .*PRIVATE KEY`、32 字节 base64 种子样式、`*.jks` 等即阻断；
4. 轮换后的新钥写入 `docs/RELEASE-KEY.md`（只记公钥与指纹），私钥离线/环境变量保管，并做两处备份。

## 五、处置结果（2026-12-12 06:58 完成）

| 步骤 | 结果 |
|---|---|
| 轮换 | 新 Ed25519 种子已生成（`keys/ota-ed25519.key`，不入库）；新公钥 `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=`，指纹 **`949e8a210e041e46`** |
| 双端内嵌 | `crates/easyssh-android/src/ota.rs:47`、`crates/easyssh-ohos/src/ota.rs:75` 均为新公钥（逐字符相同） |
| 正反验签自测 | PASS：新私钥签 manifest → 内嵌公钥验过；篡改签名/清单/错误公钥 → 全部拒绝（`scripts/ota-embedded-pubkey-selftest.ps1`，exit=0） |
| 历史清理（仅本地 mirror 有效） | mirror 上 `filter-branch` 后 `git log --all -- keys/ota-ed25519.key` = 空、旧 blob 已 gc；**但服务端仍保留对象**：删 tag `v5.3.2` 后 `raw/v5.3.2/…` 与 `raw/781bca9/…` 实测仍 **HTTP 200**（2026-12-12 07:44 复核） |
| 强推 | `main → d8fad67`、`v4-dev → 5334340`、`v5-dev → c8a63fe`（三支全部 forced update） |
| raw 复核 | `raw/main/keys/ota-ed25519.key` → **404**、`raw/v4-dev/keys/ota-ed25519.key` → **404** |
| 备份 | 清史前 bundle：`dist/bak/git-backup/EasySSH-pre-filter-20261212-063842.bundle`（128.6MB，含旧历史，仅本地取证用） |
## 六、风险结论（2026-12-12 07:00 最终）

**旧私钥已公网可取，且无法通过清史撤回。** 证据：`raw/main/...` = 404（分支已清），但 **`raw/781bca9/keys/ota-ed25519.key` = 302 → final 200**（Gitee 服务端仍保留该提交对象；本地 mirror 的 gc 不影响服务端）。

**风险关闭的唯一判据（三条同时满足）**
1. 服务端 `raw/<旧sha>/keys/ota-ed25519.key` 返回 **404**（或仓库删除重建后确认）；
2. 新版本已内嵌新公钥（指纹 `949e8a210e041e46`）并**通过真机验证**；
3. 老版本用户的**升级路径明确**（release notes + 官网/应用内提示"请升级到 v5.3.9+"，且承认旧版无法 OTA 自修复）。

**当前缓解（不依赖清史）**：密钥轮换（已完成）+ **Rust 侧版本单调校验（2026-12-12 已落地）** + 强制升级提示。

版本单调校验位置（旧清单回放防线，两端同构，详见 `docs/RELEASE-KEY.md`「防护」行）：
- 安卓 `crates/easyssh-android/src/ota.rs::ensure_version_increasing`（`ota::check` 内、验签之后调用；
  当前版本由 Kotlin 传 `BuildConfig`）；`MeScreen.kt:1500` 的 versionCode 比较降级为 UI 兜底；
- 鸿蒙 `crates/easyssh-ohos/src/ota.rs::ensure_version_increasing`（`ota_check` 内、`verify_manifest` 之后调用；
  当前版本由 ArkTS `bundleManager` 实读传入）；
- 拒绝文案统一 `OTA_VERSION|更新包版本不高于当前版本，已拒绝`。

**清史仅作减损**，不作为风险关闭依据。