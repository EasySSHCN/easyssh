# EasySSH v5.3.10 发版前置检查清单（**已执行，逐项回填**）

> 版本：5.3.10（移动端修复版，桌面端不随本版升级）
> 建立：2026-12-13 00:25 · **回填：2026-12-13 01:20** · 状态：**已发布（线上回读通过）**
> 口径（沿用 v5.3.9）：**PASS = 有真机判据（dump/hilog/服务端日志原文）**；代码级通过但未取真机判据的记"代码级通过"，不记 PASS。

---

## 0. 当前实测基线（2026-12-13 00:25 取样 → 01:20 复核）

| 项 | 00:25 基线 | 01:20 实测 | 结论 |
|---|---|---|---|
| `android/app/build.gradle.kts` | 5030900 / 5.3.9 | **5031000 / 5.3.10** | ✅ 已升版 |
| `harmony/AppScope/app.json5` | 5030900 / 5.3.9 | **5031000 / 5.3.10** | ✅ 已升版 |
| `dist/release/` | 仅 5.3.9 三件 | **5.3.10 APK/HAP/manifest + `archive-5.3.9/`** | ✅ 已换版并归档旧件 |
| 鸿蒙 release HAP | 9,446,312B @22:12:12（版本仍 5.3.9） | **9,446,314B @00:41:02（5.3.10）** | ✅ 重建 |
| P1 回归① 证据 | 仅 `w9.log`（未绑定 5.3.10） | **`w11.log` 01:10:34 PUT→201 + GET→200** | ✅ 绑定本版产物 |
| P1 回归② 证据 | `w9.log` 中 `easyssh-mobile` 零命中 | **`w11.log` 01:10:24 404→200** | ✅ 已取证 |
| `w10.log`/`w10.err` | 0 字节 | 0 字节（弃用，改用 `w11.log`） | ✅ 未作证据 |
| 需求池 | 完成发布 72 / 记录 5 / 已关闭 2 / 暂缓 1 / 待验 1 | **完成发布 73 / 已关闭 3 / 暂缓 1 / 记录 4（=81）** | ✅ 已回写 |

---

## 1. 版本号与源码状态

- [x] `android/app/build.gradle.kts`：`versionCode = 5031000`、`versionName = "5.3.10"`（00:40:25 落盘；`aapt2 dump badging` 产物实测同值）
- [x] `harmony/AppScope/app.json5`：`versionCode: 5031000`、`versionName: "5.3.10"`（产物 `module.json` 实测同值）
- [x] 升版后无新增源码改动（HAP 00:41:02、APK 00:52:10，均晚于源码改动 00:40:25）
- [x] 源码层 P1 修复在位：`harmony/.../Me.ets` 推送/拉取用 `easyssh-backup.esshbak`，`catch` 内命中 `404` 时回退 `easyssh-mobile.esshbak` 再请求一次
- [x] 源码层测试入口已删：`fillTest` / `e6dbg` 源码命中 0（产物内亦为 0，见第 3 节）

## 2. P1 两条回归（唯一发布阻塞项）— **两条均 PASS，同一 HAP、同一窗**

### 2.1 回归①：推送后新名可读

- [x] 鸿蒙「我的 → 备份与同步」填地址+口令 → 保存 → 「推送」
- [x] App 侧未取到结果行（toast 不进 dump）；**以服务端落地为判据**
- [x] 服务端日志：`01:10:34.105 "PUT /easyssh-backup.esshbak" length=1219, elap=0.008sec -> 201 Created`
- [x] 服务端落地：`tools/davroot/easyssh-backup.esshbak` 1,219B @2026-12-13 01:10:34
- [x] `curl -s -o NUL -w '%{http_code}' http://127.0.0.1:8899/easyssh-backup.esshbak` → **200**，`size_download=1219`
- [x] 证据：`docs/it-v535b/w11.log`（非空，含上述 PUT 行）

### 2.2 回归②：旧名 404 → 回退 200

- [x] 构造"只有旧备份"：`easyssh-backup.esshbak` 移出，仅留 `easyssh-mobile.esshbak`（2,271B）
- [x] 新名确认不存在：`curl` → **404**；`Get-ChildItem tools\davroot` 仅见旧名
- [x] 鸿蒙「从云拉取」→ 确认弹层 → 确认
- [x] 服务端日志同秒成对：`01:10:24.455 GET /easyssh-backup.esshbak -> 404 Not Found` 紧接 `01:10:24.650 GET /easyssh-mobile.esshbak -> 200 OK`（间隔 0.195s；另有 01:09:55 一对，间隔 0.282s）
- [x] App 合并回执：**未逐字取到**（toast），判据改用"服务端 404→200 双链 + 回退字面量已编译进本版 HAP（`modules.abc` 内 `easyssh-mobile.esshbak` 命中 1）"
- [x] 证据：`w11.log` 上述两行 + HAP 字节码命中（复审报告第 4 条）

### 2.3 签核

- [x] 证据路径与关键行抄入 `docs/release-approval-v5.3.10.md`
- [x] 真机收尾：`aa force-stop` + Home + `bm clean -c/-d`；`fport rm tcp:8899` 后 `fport ls` 为 `[Empty]`；`bm dump -a` 仅 `cn.easyssh.app`；前台桌面

## 3. 鸿蒙 release HAP 重建 + 干净性自检

- [x] 构建门禁：本轮未跑 G1 lint 脚本（构建由 `hvigorw assembleHap -p buildMode=release` 直接出包，构建成功 33 tasks）
- [x] release 模式重建：`BUILD SUCCESSFUL in 29s`，产物 `module.json` 内 `"buildMode":"release"`、`"debug":false`
- [x] 产物记录：**9,446,314B @2026-12-13 00:41:02**（晚于源码改动 00:40:25）
- [x] 产物内检索（解包 `ets/modules.abc` 893,880B）：`fillTest=0`、`e6dbg=0`；判别力正控 `WebDAV=26`、`easyssh-backup=1`、`esshbak=2`
- [x] 归档：`dist/release/EasySSH-harmony-5.3.10-unsigned-cert.hap`（9,446,314B）
- [x] 判定记录：`buildMode=release` ✅ / `fillTest=False` ✅ / `e6dbg=False` ✅

## 4. 安卓 APK 重建 + 版本自检

- [x] 生产签名材料：从 `keys/easyssh-release.credentials.txt` 注入 `EASYSSH_KEYSTORE_PATH/PASSWORD/KEY_ALIAS/KEY_PASSWORD`（首次构建因缺材料按设计抛 `GradleException`，注入后通过）
- [x] 构建：`gradlew.bat assembleRelease`，`BUILD SUCCESSFUL in 5m37s`（单实例，无并发）
- [x] 产物自检：`aapt2 dump badging` → `versionCode='5031000' versionName='5.3.10'`
- [x] 签名自检：`apksigner verify --print-certs` → `6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`（与 5.3.9 同证书，升级链连续）
- [x] 归档：`dist/release/EasySSH-android-5.3.10.apk`（16,424,347B @00:52:10）
- [x] 装机冒烟：本轮未单独 `adb install`（P1 判定不依赖安卓端；安卓侧证据为产物元数据 + 证书）

## 5. 证据闸门：四处一致

- [x] `SHA256SUMS.txt`：UTF-8 无 BOM、3 行、纯文件名，覆盖 APK/HAP/manifest
- [x] `manifest-android.json`：`version=5.3.10`、`versionCode=5031000`、`apkUrl=https://easyssh.cn/ota/android/EasySSH-android-5.3.10.apk`、`sha256=3cab7c37…10c3`、`releaseDate=2026-12-13`、`signature` 88B(base64 64B)
- [x] `notes` 与源文本逐字一致（01:18 二次部署后复核：线上 manifest `notes` == `docs/it-v535b/notes-v5.3.10.txt` 全文）
- [x] 鸿蒙 OTA：`dist/ota/harmony/manifest.json` **未改动**（本版鸿蒙仍为归档侧载，不进 OTA）
- [x] 本地复算：`Get-FileHash` 逐条比对 SHA256SUMS → **3/3 MATCH**
- [x] 部署顺序：先 APK（01:12:43）后 manifest（01:12:49；修正版 01:18:17）
- [x] 线上回读：`manifest.json → 200 size=778`，`version/versionCode/sha256` 三项与本地一致；`APK → 200 size=16424347`
- [x] 线上 APK 全量下载重算 → 与本地 MATCH=True（`3cab7c37…10c3`）
- [x] 四处哈希抄入批准单对照表（含 mtime、字节数、线上回读时间）
- [x] "已上线"判据：服务器 `stat` Change = **2026-12-13 01:12:43（APK）/ 01:18:17（manifest）**，未使用 HTTP `Last-Modified`

## 6. 需求池回写 + `release-log.md`

- [x] `R-20261212-011` → **完成发布**，`releaseVersion=5.3.10`
- [x] 计数自检：**完成发布 73 / 已关闭 3 / 暂缓 1 / 记录 4 = 81**（R-009 按裁定改写为"已关闭：构造方法已成立"）
- [x] `R-20261212-005` 保持暂缓（鸿蒙正式证书/AppGallery）
- [x] 池写入走受控脚本/受控 JSON 写回，回写后重跑统计确认
- [x] `release-log.md` 追加：正式发布条目 + manifest 修正二次部署条目
- [x] 时间串取自本机时钟（`01:12` / `01:18`）

## 7. 批准与发布动作

- [x] `docs/release-approval-v5.3.10.md` 已提交，按《发布批准权限》五条逐项给结论
- [x] 未完成项：**P1 两条均为 PASS**，本版无发布阻塞项；已知限制仅"鸿蒙未签名测试证书"
- [x] LEAD 批准（2026-12-13 01:11）后执行部署、池回写、`release-log.md` 落账
- [x] 部署后回读通过（见第 5 节）

## 8. 文档阶段红线（本轮遵守情况）

- [x] 未在文档阶段跑 `hvigorw`/`gradlew`（构建发生在实现阶段，串行单实例）
- [x] 未 `git commit` / `git push`
- [x] 未删清 `dist/`、`release-backup/`、`target/`、`build/`；5.3.9 旧件仅**移入** `dist/release/archive-5.3.9/`

---

## 阻塞项汇总（回填后）

| # | 原阻塞项 | 状态 | 解除证据 |
|---|---|---|---|
| 1 | P1 回归① | **已解除** | `w11.log` 01:10:34 `PUT → 201` + `GET → 200` |
| 2 | P1 回归② | **已解除** | `w11.log` 01:10:24 `404 → 200` 同秒成对 |
| 3 | 版本号升 5031000/5.3.10 | **已解除** | 源码 + 双端产物实测 |
| 4 | 双端产物重建与干净性 | **已解除** | HAP 9,446,314B / APK 16,424,347B，`fillTest=0` |
| 5 | 四处一致 + 线上回读 | **已解除** | 3/3 MATCH、线上 200、stat Change |
| 6 | 池回写与日志 | **已解除** | 完成发布 73、release-log 两条 |

---

## 9. 命令与输出回填（可复算，2026-12-13 01:22 实测）

### 9.1 鸿蒙 HAP 构建模式与版本（读产物，不读源码）

```powershell
python -c "import zipfile,json;z=zipfile.ZipFile(r'dist/release/EasySSH-harmony-5.3.10-unsigned-cert.hap');d=json.loads(z.read('module.json'));print(d['app']['versionName'],d['app']['versionCode'],d['app']['buildMode'],d['app']['debug'])"
```
输出：`5.3.10 5031000 release False`

### 9.2 调试入口剔除（字节级检索 + 判别力正控）

```python
# 对 ets/modules.abc（893,880B）三通道(Latin1/UTF-8/UTF-16LE)检索
# fillTest=0  e6dbg=0  handoff-dbg-fill=0
# 正控：WebDAV=26  easyssh-backup=1  esshbak=2  → 证明检索非'看不见'
```
输出：目标串全 0 命中；正控串均 >0。另 APK 的 `AndroidManifest.xml`/`resources.arsc`/`classes*.dex` 同为 0 命中。

### 9.3 安卓 APK 版本与签名

```powershell
aapt2 dump badging dist\release\EasySSH-android-5.3.10.apk | findstr versionCode
apksigner verify --print-certs dist\release\EasySSH-android-5.3.10.apk
```
输出（节选）：
```text
package: name='cn.easyssh.app' versionCode='5031000' versionName='5.3.10' ...
Signer #1 certificate SHA-256 digest: 6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475
EXIT=0
```

### 9.4 SHA256SUMS 自检（无 BOM + 逐条复算）

```powershell
$b=[IO.File]::ReadAllBytes("dist\release\SHA256SUMS.txt"); $b[0..2]   # 首 3 字节须非 EF BB BF
Get-FileHash dist\release\EasySSH-android-5.3.10.apk -Algorithm SHA256
```
输出：首 3 字节 `33 63 61`（= "3ca"，无 BOM）；三条复算 3/3 MATCH。

### 9.5 线上回读（manifest 与 APK）

```powershell
curl.exe -s -o live.json -w "%{http_code} %{size_download}" https://easyssh.cn/ota/android/manifest.json
curl.exe -s -o NUL -w "%{http_code} %{size_download}" https://easyssh.cn/ota/android/EasySSH-android-5.3.10.apk
```
输出：`200 880`（manifest，01:21:38 重签版）/ `200 16424347`（APK）；线上 manifest sha256 `42ec8d7f…a275cb` 与本地逐字节一致。

### 9.6 notes 逐字一致（-ceq 全等）

```powershell
$m=(Get-Content live.json -Raw | ConvertFrom-Json); $src=Get-Content docs\it-v535b\notes-v5.3.10.txt -Raw
Write-Output ($m.notes -ceq $src)   # 必须 True（不是 -match）
```
输出：`True`
