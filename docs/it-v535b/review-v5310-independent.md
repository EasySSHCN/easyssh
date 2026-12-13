# EasySSH v5.3.10 发版材料独立审核（第三方确认）

- 审核人：独立审核子代理 `review-easyssh-5310`（不采信实现方结论性文字，全部回产物/日志/哈希复核）
- 审核时间：2026-12-13 01:11–01:20（Asia/Shanghai）
- 纪律：只读；未改文件、未部署、未重启、未连真机（仅做 HTTP 只读回读）
- 结论：**VERDICT=FAIL**（产物层与行为判据通过；发版**材料/单据层**未满足自身清单与《发布批准权限》要求）

---

## 1. 产物一致性 — **PASS（附时点警告）**

`Get-FileHash` 实测（2026-12-13 01:12 复算）：

| 文件 | 字节 | sha256 | 与给定期望 |
|---|---|---|---|
| `dist/release/EasySSH-harmony-5.3.10-unsigned-cert.hap` | 9,446,314 | `74e3f4506133d32206bc7649169389f79a998a49006a66fcacbcd301c98763e2` | 一致（9,446,314B / 74e3f450） |
| `dist/release/EasySSH-android-5.3.10.apk` | 16,424,347 | `3cab7c37d8bfb7cad381f89fd1fdaae011891a9b24fc1567bee8f97472e910c3` | 一致（16,424,347B / 3cab7c37） |

与 `SHA256SUMS.txt` 逐条比对（现文件 280B、mtime 01:13:35、首 3 字节 `51 99 97` = 无 BOM）：
3 条全部 **MATCH**（5.3.10 apk、5.3.10 hap、`manifest.json` = `b47e538e…`）。

**时点警告（必须记录）**：审核开始时（01:11 首次读取）该文件为 **289B / mtime 2026-12-12 13:23:05**，内容只有 3 条 5.3.9 条目
（`2f7254d5…apk`、`2881b70b…hap`、`dc345f28…manifest-android.json`），**不含任何 5.3.10 条目**；随后于 01:13:35 被重建。
即"SUMS 与产物一致"成立的前提是"取 01:13:35 之后的那一版"，此前材料处于不一致状态。

## 2. 版本串与调试入口 — **PASS**

- HAP（`Expand-Archive` 解包）：`module.json` → `"versionName":"5.3.10","versionCode":5031000,"buildMode":"release","debug":false`；
  `pack.info` → `version:{code:5031000,name:"5.3.10"}`。
- APK（`aapt2 dump badging`）：`package: name='cn.easyssh.app' versionCode='5031000' versionName='5.3.10'`
  （另在 `AndroidManifest.xml` 偏移 7128 命中 versionCode 整数 `58 C4 4C 00` = 5031000；旧值 5030900 零命中）。
- 调试入口字节级检索（Latin1 + UTF‑16LE 双通道）：`fillTest` / `e6dbg` / `handoff-dbg-fill` 在
  `ets/modules.abc`(893,880B)、`module.json`、`resources.index`、`.pages.info`、APK 的
  `AndroidManifest.xml`/`resources.arsc`/`classes.dex`/`classes2.dex`/`classes3.dex` 中 **全部 0 命中**。
- 附：`apksigner verify --print-certs` → `EXIT=0`，`Signer #1 certificate SHA-256 = 6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`，
  与清单要求一致；签名证书与 5.3.9 同一张，升级链连续。

## 3. P1 两条判据 — **PASS**（证据：`docs/it-v535b/w11.log`，2,088B，mtime 2026-12-13 01:10:47）

原始行（逐字）：

```
15: 01:09:55.038 - INFO    : 127.0.0.1 - (anonymous) - [2026-12-12 17:09:55] "GET /easyssh-backup.esshbak" depth=0, elap=0.003sec -> 404 Not Found
16: 01:09:55.298 - INFO    : 127.0.0.1 - (anonymous) - [2026-12-12 17:09:55] "GET /easyssh-mobile.esshbak" depth=0, elap=0.205sec -> 200 OK
17: 01:10:24.455 - INFO    : 127.0.0.1 - (anonymous) - [2026-12-12 17:10:24] "GET /easyssh-backup.esshbak" depth=0, elap=0.002sec -> 404 Not Found
18: 01:10:24.650 - INFO    : 127.0.0.1 - (anonymous) - [2026-12-12 17:10:24] "GET /easyssh-mobile.esshbak" depth=0, elap=0.002sec -> 200 OK
19: 01:10:34.105 - INFO    : 127.0.0.1 - (anonymous) - [2026-12-12 17:10:34] "PUT /easyssh-backup.esshbak" length=1219, elap=0.008sec -> 201 Created
20: 01:10:47.629 - INFO    : 127.0.0.1 - (anonymous) - [2026-12-12 17:10:47] "GET /easyssh-backup.esshbak" depth=0, elap=0.002sec -> 200 OK
```

- ① `PUT /easyssh-backup.esshbak → 201 Created`（L19）✅（清单写 204，实际 201，语义等价：创建成功）
- ② `GET /easyssh-backup.esshbak → 200 OK`（L20，与 PUT 同一通道同一会话）✅
- ③ `GET 新名 → 404` 紧接 `GET /easyssh-mobile.esshbak → 200 OK`（L15‑16、L17‑18，两组）✅

旁注：`w10.log`（2,504B @00:36:45）**只有 GET，无任何 PUT**，L15 出现一次新名 200（疑似上一轮遗留），
不足以独立证明"推送后新名可读"；`w10.err`/`w11.err` 均 0 字节（按工作区证据纪律，0 字节不能当证据，只能当"无错误输出"）。

## 4. 未验证项单列 — **FAIL（清单存在但与当前事实不一致，方向为"已完成的仍写成未完成"）**

| 文件:行 | 现写法 | 实际 |
|---|---|---|
| `DELIVERY.md:34-36` | 「未取证项 **0 项**」（更新于 00:30） | 与 00:30 时点一致 |
| `DELIVERY.md:40` | P1`R-20261212-011`「**已修复-待真机验证**…旧名 404 回退分支未单列取证」 | **已取证**：`w11.log` L19/L20 + L15‑18，01:10 PASS |
| `DELIVERY.md:43` | 池统计「完成发布 **72** … 已修复-待真机验证 **1**」 | 实测 01:14：**完成发布 73 / 记录 5 / 已关闭 2 / 暂缓 1**，无"待验"态 |
| `DELIVERY.md:49` | 「本版发布用包 `app-release.apk` = **16,424,351B**」 | 5.3.10 产物为 **16,424,347B**（16,424,351B 是 5.3.9） |
| `docs/release-checklist-v5.3.10.md:14-21` | 基线表仍写"未升版/无 5.3.10 产物/池 72" | 全部已过时（该文件整体未随发布更新） |
| `docs/it-v535b/backlog-20261213.md:24,46-49` | 「完成发布 72 … 已修复-待真机验证 1」「P1 未落实」 | 同上，为 00:30 快照，未加"已被 01:10 覆盖"注 |

真实剩余非验收缺口（我复核后仍成立，且应单列）：①鸿蒙「失败路径可见化」真机未触发（代码级通过，无真机判据）；
②鸿蒙正式发布证书（`R-20261212-005`）暂缓，HAP 仅侧载不进 OTA；③线上 `manifest` notes 文案遗留项（B‑09，刻意下版改）；
④`raw/<sha>/keys/ota-ed25519.key` 仍 200（B‑10）。这四项在 `DELIVERY.md` 里只有 ①③ 被点到，②被点到，④只在旧段落。

## 5. 红测试/闸门 — **FAIL（无"12 项硬闸"枚举实体；50 个复选框 0 勾选、0 条命令输出）**

`docs/release-checklist-v5.3.10.md`（12,803B @00:27:35）实测：`- [ ]` **50** 个、`- [x]` **0** 个。
文件内没有名为"12 项硬闸"的清单；最接近的是 §「阻塞项汇总」**6 项**（P1①/P1②/升版/重建/证据闸门/池回写），
其中 §1‑§7 全部为未勾选状态，**没有任何一项附命令输出**（文件自身要求"每项必须附可复算的证据路径"）。

我独立复算能确认为真的硬闸（因此判"产物达标但材料未留痕"）：

| 闸 | 独立证据 | 判定 |
|---|---|---|
| HAP `buildMode=release` / `debug=false` | `module.json` 原文 | 有证据支持 |
| HAP 内 `fillTest`/`e6dbg` = 0 | 字节检索全 0 命中 | 有证据支持 |
| APK versionCode/Name = 5031000/5.3.10 | `aapt2 dump badging` | 有证据支持 |
| APK 生产签名证书 = 6616979d…c475 | `apksigner verify --print-certs` EXIT=0 | 有证据支持 |
| `SHA256SUMS.txt` 无 BOM + 全 MATCH | 首 3 字节 + 逐条 Get-FileHash | 有证据支持（01:13:35 版） |
| `manifest` 版本/码/apkUrl/sha/日期/签名 | `manifest.json` 全文，`signature` 88B base64 = 64B | 有证据支持 |
| 鸿蒙 OTA manifest 未改动 | `dist/ota/harmony/manifest.json` 仍 5.3.4/5030400 @12‑10 | 有证据支持 |
| **notes 与 `docs/release-notes-v5.3.10.md` 逐字一致** | manifest notes 为**浓缩改写句**（约 130 字），源文件为 Markdown 全文 | **只是勾选/不成立** |
| 鸿蒙构建前门禁（`lint-harmony-clickable` G1=0 / overlay-order） | 全仓无 00:41 后的门禁或 hvigor 日志 | **只是勾选** |
| 安卓装机冒烟 `dumpsys` 版本核对（本版） | 无本版 `dumpsys` 输出文件 | **只是勾选** |
| 线上回读（四处一致第 4 处） | 我实测：manifest HTTP 200 内容≡本地；APK 下载 16,424,347B、sha256 `3cab7c37…` MATCH=True；`Last-Modified` 17:12:43Z/17:18:17Z = 本地 01:12:43/01:18:17 | 有证据支持（但**实现方未留回读日志**，`release-log.md` 仅自述 stat Change） |
| `docs/release-approval-v5.3.10.md` | **文件不存在** | **缺失**（清单 §7 硬要求） |

## 6. 池口径 — **PASS（统计）/ FAIL（R-009 措辞）**

`reqpool/requirements-pool.json`（278,510B，mtime 2026-12-13 01:13:40）实测 81 条：
**完成发布 73 / 记录 5 / 已关闭 2 / 暂缓 1**（73+5+2+1=81），`未取证-待补验` 0 条、`已修复-待真机验证` 0 条
→ 与 `release-log.md` 新增的「正式发布 2026-12-13 01:12」条目及清单 §6 期望值（73/5/2/1）**一致**。

- `R-20261212-011`：`status=完成发布`、`releaseVersion=5.3.10`，detail 已附 01:10 双判据与 `w11.log` → 一致。
- **`R-20261212-009`：`title` 仍为「C-03 冲突裁决需双端同时改动才能构造（**单设备不可验**）」** — LEAD 裁定的改写未落地；
  `detail` 虽已写"原结论已被推翻"，但标题与 `releaseVersion=5.3.9` 未动 → **FAIL**。

---

## 必须修（阻断发布）

1. **`docs/release-approval-v5.3.10.md` 缺失**：清单 §7 要求按《发布批准权限》五条逐项给结论，且"LEAD 批准后再部署"；
   现线上已于 01:12 部署，`coord/inbox/EasySSH.md` 中**无 5.3.10 批准留痕**（仅 L101/L169 为 5.3.9 与"后续须先批准"的教训）。
   部署已发生，只能补单据并在单据中如实写明"先部署后补单"。
2. **`release-checklist-v5.3.10.md` 50 项 0 勾选、无任何命令输出**：该文件是发布证据闸门本身，
   现状无法复算"哪些闸跑过"。至少把可复算项（buildMode、fillTest/e6dbg、aapt2、apksigner、SUMS、线上回读）逐项回填命令+输出摘要。
3. **`DELIVERY.md` 未同步**（`:40` P1 仍"待真机验证"、`:43` 池 72/1、`:49` 包体 16,424,351B=5.3.9）：
   与 01:13 落定的池 73 与 16,424,347B 冲突，属"把已完成写成未完成"+"体积口径指向旧包"。
4. **`manifest.notes` 与 `docs/release-notes-v5.3.10.md` 非逐字一致**（清单 §5 明写"逐字一致"）：
   现 notes 为浓缩句且删掉了「老备份不成孤儿/改名细节/服务端旧文件不自动迁移」等用户须知；要么改回源文，要么改口径并留理由。
5. **`R-20261212-009` 标题仍含"单设备不可验"**：按 LEAD 裁定改写（detail 已推翻该结论，标题与之自相矛盾）。

## 建议（不阻断）

1. 线上 `manifest.json` 与 APK 响应**无 `Cache-Control`** 头（实测空）：作为 OTA 升级判定入口，建议加
   `Cache-Control: no-cache, must-revalidate` 并回读确认（工作区已把该条列为规范）。
2. `SHA256SUMS.txt` 现覆盖 `manifest.json`，但清单 §5 写的是 `manifest-android.json`；`dist/release` 同时存在两份同内容文件（741B，
   hash 同为 `b47e538e…`）——建议清单与产物二选一，或 SUMS 两条都列，避免下轮"哪份是清单"的歧义。
3. `w10.log` 无 PUT、`w11.log` 才完整：建议在 P1 结论处直接标注"以 `w11.log` 为准"，并说明 `w10` 只作回退分支旁证；
   `w10.err`/`w11.err` 0 字节应注明"无错误输出"而非当作证据。
4. 鸿蒙侧**无 00:41 之后的构建/门禁日志**（`apk-build-5310*.log` 只有安卓两份，`apk-build-5310.log` 还是失败记录：缺签名材料）：
   建议把 HAP 的 hvigor 构建日志与 `build-harmony-guarded.ps1` 输出一并归档，否则"buildMode=release、测试入口已剔除"只能靠解包反推。
5. `backlog-20261213.md`（00:30 快照）与 `HANDOFF-20261212-2400.md` 的池统计已被 01:13 覆盖，建议加一行"已被 01:12 发布覆盖"横幅，
   避免下一个会话把 72/1 当现状。
6. 时间串不一致：日志内 `[... 17:09:55]` 与行首 `01:09:55` 相差 8 小时（wsgidav 按 UTC 打 request 行）：建议在证据说明里注明，
   否则"本次时刻"核对易被误判为旧日志。
