# EasySSH 移动端 / Windows OTA 交付就绪度总表（2026-12-20，全平台最新状态）

- 性质：只读汇总；未改代码、未构建、未联网、未连设备。
- 本文件记录 2026-12-20 全平台最新发布状态；此前移动端发布、CH-A/CH-B 窗口和第一次 Windows intake 失败记录保留在 §七“历史记录”。
- 最新事实来源：
  - Android 5.4.1 stable/legacy/官网发布与回读：`docs/ota-stable-release-20261220.md`
  - Windows 5.4.1 构建、发布、工具修复与回读：`docs/windows-release-build-20261220.md`
  - HarmonyOS release 模式 HAP 构建/验签/签名材料盘点：`docs/ota-harmony-release-build-20261220.md`
  - CH-A 最终安装复验：`docs/it-v535b/ota-cha-puremode-retest/REPORT.md`
  - CH-B 窗口：`docs/it-v535b/ota-chb-20261220/REPORT.md`
  - Harmony 构建（debug）与 UI：`docs/ota-harmony-build-20261220.md`、`docs/ota-harmony-ui-20261219.md`
  - 回滚 runbook：`docs/ota-mobile-deploy-rollback-20261220.md`
  - 复审：`docs/ota-review-1-20261219.md`、`docs/ota-review-2-20261220.md`、`docs/ota-review-3-20261220.md`、`docs/ota-review-4-20261220.md`
- 口径：
  - 状态以可复核代码、本地哈希/验签、既有报告与命令输出为准；
  - 线上事实引用 `docs/ota-stable-release-20261220.md`、`docs/windows-release-build-20261220.md` 的已执行记录；本轮只做本地文件哈希核对，未重新联网；
  - 本地文件哈希为本轮 `Get-FileHash -Algorithm SHA256` 实测（Windows 产物、Harmony 两个 HAP、Android 清单/APK、官网中英文下载页等）。

## 总体判定

**Android + Windows + 官网 5.4.1 已发布/回读 PASS；HarmonyOS 正式发布待 AGC release 证书/profile（BLOCKED）。**

- **Android**：mobile stable=5.4.1（stable/beta 各 2 ABI）与 legacy 5.4.1 已部署，`mobile-ota-verify-live.ps1 -ExpectVersion 5.4.1` 36/36 PASS / `MOBILE-OTA-LIVE=PASS`；CH-A 系统安装最终 PASS（LB 手动 Huawei ID 确认，5.4.1/5040100）；CH-B 完成安装/UI 基础项，检查更新/自动检查/官网跳转 NOT_RUN。
- **Windows**：5.4.1 全部产物已脱敏 CLEAN 并完成统一发布；`site-data.json latestVersion=5.4.1`；`verify-release.ps1 -Version 5.4.1` 4/4 PASS；gateway exe 已落位 `releases/v5.4.1`（未切换 current、未重启）；`downloads/SHA256SUMS` 含 5.4.1 各产物与 source。
- **官网**：mobile/legacy 清单保持 5.4.1；中/英文下载页保持 `/ota/mobile/manifest.json` 与 Android 5.4.1，Windows 下载卡数据为 5.4.1；服务端 `sync.js`、`intake-release.sh` 两处修复已备份后生效。
- **HarmonyOS**：新增 release 模式 HAP `dist/release/EasySSH-harmony-5.4.1-unsigned-cert.hap`（17,307,267B / `836349cc…aff0e`，module 5.4.1/5040100、buildMode=release、debug=false），但验签结果 `profile_type=debug` FAIL；本机 6 个 `.p7b` 全部为 debug profile（包括命名含 `release_harmony` 者）。缺 AGC release `.cer/.p7b/.p12` + alias/口令或 AGC 登录；未进 OTA、未上官网下载。

## 一、移动端方案条款交付状态

| # | 方案条款 | 状态 | 可复核证据 | 缺口/备注 |
|---|---|---|---|---|
| 1 | 统一 mobile 清单（`easymobile-ota-v1`）+ `.sig` 原始字节验签 | **PASS** | Android `crates/easyssh-android/src/ota_canon.rs:283-311`；Harmony `crates/easyssh-ohos/src/ota.rs:448-478`；`docs/ota-review-1-20261219.md`；`docs/ota-stable-release-20261220.md:47-52,59-67` 线上清单验签/回读；本地 stable 清单 `8e127bef…a988` | Android stable 清单已部署；Harmony variant 仍缺省（见 §二/§三） |
| 2 | Android 自动检查 / 频率（startup/daily/weekly/off）/ Beta 渠道 | **PASS（静态+CH-A 部分）** | `android/.../ui/ota/OtaAutoCheckRunner.kt`（`docs/ota-review-2-20261220.md`）；`OtaAutoCheckPolicy.kt:43-48`；`MeScreen.kt:1646-1671`；`docs/ota-cha-test-20261220.md:16,23`；CH-A 最终复验 Beta 开启（`docs/it-v535b/ota-cha-puremode-retest/REPORT.md` §一.2） | 自动检查网络重试/失败不写时间戳无 Android 单测与真机断网证据 |
| 3 | Android 下载 / SHA-256 / APK 预检 / FileProvider / 系统安装器拉起 | **PASS** | `docs/ota-cha-test-20261220.md:17-19`；`docs/it-v535b/ota-cha-puremode-retest/REPORT.md` §一.3–§一.5（检查/下载/继续安装/LB 帐号确认/安装成功/5.4.1/5040100）；`OtaInstaller.kt:135-201`；`docs/ota-android-release-build-20261220.md`（cert `6616979d…c475`） | 端到端系统安装闭环已 PASS |
| 4 | Android 失败重试 / 官网手动下载 / 下载中断续传 / Wi-Fi-only | **UNVERIFIED** | `SshBridge.kt`、`MeScreen.kt` 静态代码存在手动重试/官网按钮；`docs/ota-review-1-20261219.md` P2-4 指出续传/Wi-Fi 设置缺项；CH-A 测试未覆盖网络失败/重试/官网跳转 | 续传/Wi-Fi-only 属未完成交付项；手动重试/官网仍需真机或单测证据 |
| 5 | Harmony 自有清单 / 不展示 hdc / 无应用内 HAP 安装 | **PASS（CH-B 界面项）** | `docs/it-v535b/ota-chb-20261220/REPORT.md` 步骤3：官方源存在/不可编辑/无 TextInput/无保存/无 hdc install；`Me.ets:1272-1333`；`docs/ota-harmony-build-20261220.md` | 仅验证显示/无编辑入口（CH-B 安装的是 debug HAP `a5ad82b5`） |
| 5b | Harmony 官网跳转（`ctx.openLink` 打开下载页） | **NOT-RUN** | `Me.ets`/`Index.ets` 静态代码；CH-B `REPORT.md` 步骤6：前往官网下载 NOT_RUN | 可选 CH-B 小窗补验 |
| 6 | Harmony 自动检查 / 频率 / 锁屏门控 / AlertDialog | **NOT-RUN（构建/静态 PASS）** | `harmony/entry/src/main/ets/pages/Index.ets`（pending/解锁补查、`signatureVerified` 守卫、`AlertDialog.show`）；`otaAuto.ets`；`docs/ota-harmony-ui-20261219.md` §六；CH-B `REPORT.md` 步骤3：四档频率显示 PASS，切换/持久化 NOT_RUN；步骤5 冷启自动检查 10s NOT_RUN | **重新上锁不关闭 AlertDialog 仍为已知限制**（见 §三） |
| 7 | 防降级 / versionCode 严格递增 / minVersion 门 / 灰度 / ABI 顺序 | **PASS（静态）** | Android `crates/easyssh-android/src/ota.rs:320-397`；Harmony `crates/easyssh-ohos/src/ota.rs:555-679`；灰度公式 `ota_canon.rs:314-331` / `easyssh-ohos/src/ota.rs:482-495`；`docs/ota-review-1-20261219.md`；`scripts/mobile-ota-publish.ps1:525-527` `-MinVersion` 必填 | Rust 客户端空 `minVersion` 防御性备注保持（`docs/ota-review-2-20261220.md`） |
| 8 | 失败回滚 / 撤回清单 / 渠道撤回 | **NOT-RUN** | 备份 `/root/ota-backups/20261220-stable-20261220-093238/`（`docs/ota-stable-release-20261220.md` §一）；回滚模板 §四；本次未执行回滚 | 有备份与回滚模板，无演练执行证据 |
| 9 | 发布脚本 / 门禁 / 回读 | **PASS** | `docs/ota-stable-release-20261220.md:10-52`：stable/legacy 已部署、36/36 PASS / `MOBILE-OTA-LIVE=PASS`；`docs/windows-release-build-20261220.md` §10.3：`verify-release 4/4 PASS`；`docs/ota-mobile-deploy-rollback-20261220.md`；`docs/ota-review-3-20261220.md` | 全平台发布与回读完成 |
| 10 | 官网移动下载页 5.4.1 文案/链接更新 | **PASS** | `docs/ota-stable-release-20261220.md` §2.3/§3.4；本地 `site-server/site/download.html:97-100`（23113B / `2797e9ff…6d0e`）、`site-server/site/en/download.html:90-100`（19679B / `872255c5…c5d2`）；`docs/windows-release-build-20261220.md` §10.3 页面与 site 源哈希一致 | 中/英文页均保留 `/ota/mobile/manifest.json` 与 Android 5.4.1；无 debug HAP 链接 |
| 11 | 发布/验签工具链自检（Ed25519 / manifest） | **PASS** | `docs/ota-mobile-publish-20261219.md` `MOBILE-OTA-SELFTEST=PASS`；`docs/ota-review-3-20261220.md` 公开公钥验签 pending/old 清单 True；`docs/ota-stable-release-20261220.md` 线上回读 | 新增门禁由复审/部署回读覆盖 |
| 12 | CH-A 真机端到端（5.4.0→5.4.1 系统安装） | **PASS** | `docs/it-v535b/ota-cha-puremode-retest/REPORT.md` §一：5.4.0 基线、Beta 开启、检查更新/下载、继续安装、华为帐号密码页由 **LB 手动**确认、安装后 `dumpsys package` 5.4.1/5040100、About 页 `v5.4.1 (5040100)`、权限还原/force-stop/pm clear/HOME/保留 5.4.1；纯净模式全程未触碰 | 第一轮 BLOCKED 记录保留在该报告 §二 |
| 13 | CH-B 鸿蒙真机验证 | **PASS（安装/UI）；OTA 步骤 NOT-RUN** | `docs/it-v535b/ota-chb-20261220/REPORT.md`：未锁屏；HAP `a5ad82b5…8c9e` 安装成功；`bm dump` 5.4.1/5040100/debug=true；OTA 区官方源/无编辑/无保存/无 hdc/Beta 开关/四档频率显示 PASS；收尾 force-stop+Home+`bm clean -c -d`+`setmode 600`、HAP 保留、无测试进程、launcher | **已执行并释放**；检查更新/自动检查 10s/官网跳转 NOT_RUN（LEAD 立即收尾）；可选小窗补验 |
| 14 | Rust 单测（Android/Harmony OTA） | **NOT-RUN / UNVERIFIED** | `docs/ota-m0-android-baseline-20261219.md:181,202`（测试建议）；`docs/` 无 `cargo test ... easyssh-android/ohos` 的 `test result: ok` 记录；`docs/ota-review-2-20261220.md:118` | 需补 `cargo test` 输出留档 |
| 15 | Android 构建（debug + release 5.4.0/5.4.1） | **PASS** | `docs/ota-android-build-20261219.md:15-16`；`docs/ota-android-release-build-20261219.md:12-17,171,183-225`；`docs/ota-android-release-build-20261220.md:13-18,173,179,189-229` | 构建与 CH-A 端到端均 PASS |
| 16 | Harmony 构建（debug HAP 5.4.1） | **PASS（构建）；发布 BLOCKED** | `docs/ota-harmony-build-20261220.md:17-19,35-38,87,133`：18,606,443B / `a5ad82b5…8c9e`；CH-B 安装/UI 验证；`module.json debug=true, buildMode=debug` | **CH-B 验证用 debug 包；不得进入 OTA/官网** |
| 17 | Harmony release 模式构建与验签 | **FAIL（签名门禁）；发布 BLOCKED** | `docs/ota-harmony-release-build-20261220.md` §3–§5：`dist/release/EasySSH-harmony-5.4.1-unsigned-cert.hap` 17,307,267B / `836349cc…aff0e`；module 5.4.1/5040100、buildMode=release、debug=false；`verify-hap-signature.ps1` → `HAP-SIGN-RESULT=FAIL reason=debug_profile`（`profile_type=debug`） | **缺 AGC release 证书/profile；未进 OTA、未上官网下载**（见 §三） |

## 二、Windows 5.4.1 与官网统一发布（2026-12-20）

事实来源：`docs/windows-release-build-20261220.md`（最终状态 §0、§10）。

| 项 | 产物/状态 | 大小 | SHA-256 / 证据 |
|---|---|---:|---|
| Windows NSIS 安装包 | `dist/EasySSH-5.4.1.exe` | 3,585,410 B | `dfdf9e21da789a9910c4dea920de4edd87a83f1ec05927b6502f7a6c36c44a6c`；脱敏 CLEAN；官网下载卡数据 5.4.1 |
| Windows portable / update | `dist/EasySSH-5.4.1-portable.exe`、`dist/EasySSH-5.4.1-update.exe` | 10,886,144 B | `b16becbc15aa8c8162ae9a76a5bb080b3d14c631a4540f95747783c075d70e70`；全部脱敏 CLEAN |
| Windows portable zip | `dist/EasySSH-5.4.1-win32-x64-portable.zip` | 4,713,843 B | `3f0e01e30ee2c3966163bbfe46c5237ac6b2af65f2e2a5e51a9c8ee39bf11d78`；CLEAN |
| Windows source | `dist/EasySSH-5.4.1-source.zip` | 110,282,143 B | `c73d652d00645b7be722bd4095e347c0cbd1ed9212184fa53ccc56b4ea6a346e`；已同步 webroot downloads 并入 `SHA256SUMS`（`sha256sum -c` exit 0） |
| gateway exe | `dist/EasySSH-gateway-5.4.1/easyssh-gateway.exe` | 9,353,216 B | `ab91e0ce79077d77d89bf3f1c11edc4d49fb9eea6058dfc6a810a60fd202c3e9`；已落位 `releases/v5.4.1`（未切换 current、未重启服务） |
| 官网数据/版本 | `site-data.json` | — | `latestVersion=5.4.1`、`update.latestVersion=5.4.1`、`latest.source=EasySSH-5.4.1-source.zip`（`docs/windows-release-build-20261220.md` §10.3） |
| 下载清单 | `downloads/SHA256SUMS` | — | 含 5.4.1 六行（portable/source/update/update.exe.enc/zip/exe），`sha256sum -c` exit 0（同文档 §10.3） |
| 发布门禁 | `verify-release.ps1 -Version 5.4.1` | — | **4/4 PASS**，exit 0（官网版本、changelog、portable token、zip token；同文档 §9.5/§10.3） |
| 官网移动/legacy 清单 | `/ota/mobile/manifest.json` / `/ota/android/manifest.json` | 7,383B / 913B | 均 200，version=5.4.1（`docs/windows-release-build-20261220.md` §9.6/§10.3） |
| 官网中/英文页 | 本地 `site-server/site/download.html`、`site-server/site/en/download.html` | 23,113B / 19,679B | `2797e9ff…6d0e` / `872255c5…c5d2`；均指向 `/ota/mobile/manifest.json` 与 Android 5.4.1；Windows 下载卡数据 5.4.1（同文档 §10.3） |

服务端工具修复（均已备份后生效）：

- `sync.js`：备份 `/opt/dsh/workspace/easyssh-site/tools/sync.js.bak-20261220-ota`；在旧产物清理循环增加目录跳过（`if (fs.statSync(...).isDirectory()) continue;`），消除 `/downloads/ops` `EISDIR`；`node --check` 通过（`docs/windows-release-build-20261220.md` §9.2）。
- `intake-release.sh`：备份 `/opt/dsh/workspace/easyssh-site/tools/intake-release.sh.bak-20261220-ota2`；兼容 `EasySSH-gateway-*` 目录与 `SHA256SUMS.txt`（含 CRLF 转换校验），并将 `EasySSH-$VER-source.zip` 同步到 webroot downloads；`bash -n` 通过；重跑 intake exit 0（同文档 §10.1–§10.2）。
- gateway 套件已落位 `/opt/dsh/workspace/easyssh-gateway/releases/v5.4.1`（4 文件，exe 哈希 `ab91e0ce…c3e9`）；`current` 仍为旧目录，未切换、服务未重启（同文档 §10.2）。
- 发布全程未 `git commit` / `git push`；未启动被测 Windows exe；当前无 EasySSH 进程（同文档 §10.4）。

## 三、当前剩余 / 阻塞（单列）

1. **HarmonyOS 正式发布待 AGC release 证书/profile（BLOCKED）**：
   - 当前 release 模式 HAP `dist/release/EasySSH-harmony-5.4.1-unsigned-cert.hap`（17,307,267B / `836349cc88b4181ec455c3ca43ab82f7aca48e9620ebd98ee8c7327a6d5aff0e`）虽 `buildMode=release`、`debug=false`、module 5.4.1/5040100，但 `verify-hap-signature.ps1` 输出 `profile_type=debug` / `HAP-SIGN-RESULT=FAIL reason=debug_profile`（`docs/ota-harmony-release-build-20261220.md` §4–§5）。
   - 本机 `C:\Users\ZhenAn\.ohos\config\*.p7b` 共 6 个，`verify-profile` 全部 `type=debug`，其中包括命名 `release_harmony_...p7b` 者；不存在 release profile（同报告 §6）。
   - 需 LB 提供：AGC 签发 release `.cer`、release `.p7b`（bundle `cn.easyssh.app`）、对应 `.p12` 及 keyAlias/keystore 口令/key 口令，或提供 AGC 登录在受控环境自动签名（同报告 §7）。
   - 当前该 HAP **未进 OTA、未上官网下载**；`dist/ota/harmony/manifest.json` 仍为旧件未动（同报告 §5）。
2. **Harmony 重新上锁未关闭 AlertDialog（已知限制）**：`harmony/entry/src/main/ets/pages/Index.ets:229-236` 中 `AlertDialog.show` 无可靠关闭句柄；`docs/ota-harmony-ui-20261219.md:128` 记录 relock 不主动关闭弹窗，主按钮 action 有 `locked || destroyed` 守卫；是否覆盖锁屏需真机确认（CH-B 未测）。
3. **可选 CH-B 小窗补验**：CH-B 已执行并释放；`docs/it-v535b/ota-chb-20261220/REPORT.md` 步骤4–6“检查更新/冷启自动检查 10s/前往官网下载”均 NOT_RUN；Beta 切换/四档频率持久化 NOT_RUN。非 Android/Windows 发布阻断。
4. **工作区历史未提交改动未提交**：未 `git commit` / `git push`；`git status --short` 仍包含主体代码、`site-server/site/download.html`、`site-server/site/en/download.html`、本表及发布/审批/构建文档等改动（含未跟踪文件）。属交付整理项。
5. **其它非阻塞验证缺口（结论保持）**：Rust OTA 单测无 `test result` 留档；Android 自动检查网络重试/失败不写时间戳、手动重试、官网跳转、下载续传、Wi-Fi-only 缺真机/单测闭环证据。

## 四、Android 最终产物哈希与状态

> 本地哈希为 `Get-FileHash -Algorithm SHA256` 实测；线上部署/回读事实引用 `docs/ota-stable-release-20261220.md`（2026-12-20 09:32–09:37 执行），本轮未联网。

| 产物 | 本地路径 | 大小 | SHA-256 | 状态 |
|---|---|---:|---|---|
| Android 5.4.0 release APK（基线） | `dist/release/EasySSH-android-5.4.0.apk` | 16,532,779 B | `5d5ecd90243b730aed975ab2b2298bd8cf8eb4a0ebe4bc6a2d5581652a846002` | CH-A 安装/回滚基线；不用于线上清单 |
| Android 5.4.1 release APK（stable/beta 同字节） | `dist/release/EasySSH-android-5.4.1.apk`；副本 `dist/ota/android-541/`、`dist/ota/mobile-stable-pending/` | 16,532,779 B | `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` | **已部署**：stable、beta、legacy URL 均线上回读一致 |
| 线上 stable mobile 清单 | `dist/ota/mobile-stable-pending/manifest.json` | 7,383 B | `8e127befee0f8bfd5f9582c468c9b1cbf19fb0d1e76e0b7cd180babeda9ba988` | **已部署**；公开公钥验签 True；仅 android（stable×2+beta×2） |
| stable mobile 清单签名 | `dist/ota/mobile-stable-pending/manifest.json.sig` | 89 B | `85029ac855b0ae77e762216bf42b68d05b3c82966f84670f4d8a2eebf3c17c97` | **已部署**，89B base64+LF |
| legacy 5.4.1 清单 | `dist/ota/android-541/manifest.json` | 913 B | `49b6af1be020e080594d7365f0ce6a93e8804f2f418421731d1decf70f42eae9` | **已部署**；旧扁平协议，HTTP 200 |
| legacy 5.4.1 APK | `dist/ota/android-541/EasySSH-android-5.4.1.apk` | 16,532,779 B | `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` | **已部署** |
| 官网中文下载页 | `site-server/site/download.html` | 23,113 B | `2797e9ffe64f6717f474b04d382c18156becc4cd280cc4b18fe4dba3c77f6d0e` | **已更新并回读**；含统一清单、stable 5.4.1 直链/SHA256 |
| 官网英文下载页 | `site-server/site/en/download.html` | 19,679 B | `872255c57663796952906c2956b350979871986cc0b195e15e15091dc655c5d2` | **已更新并回读**；移动端区块；无 debug HAP 链接 |
| beta mobile 清单（历史） | `dist/ota/mobile-beta/manifest.json` | 6,387 B | `f5fcddc4f55a48fc110510a6ced75d4771cf8f8a1d5d7f10cfa9d79147f96406` | 历史：旧线上 stable=5.3.10+beta=5.4.1；已备份 `/root/ota-backups/20261220-stable-20261220-093238/` |
| beta mobile 清单签名（历史） | `dist/ota/mobile-beta/manifest.json.sig` | 89 B | `0dbfbe2c8b9f146c3c1a0caba4a06ba490549e284e2c765d3071d9a8508bb9f0` | 历史；已备份 |
| Harmony 5.4.1 debug HAP（CH-B 验证用） | `harmony/entry/build/default/outputs/default/entry-default-signed.hap`（归档同 `a5ad82b5`） | 18,606,443 B | `a5ad82b52271d3fb89aecbfafb013ee84bee13a69ed56f8e346694acbad28c9e` | CH-B 已安装/UI 验证；debug 构建，不发布 |
| Harmony 5.4.1 release 模式 HAP（debug profile） | `dist/release/EasySSH-harmony-5.4.1-unsigned-cert.hap` | 17,307,267 B | `836349cc88b4181ec455c3ca43ab82f7aca48e9620ebd98ee8c7327a6d5aff0e` | 归档侧载件；buildMode=release/debug=false，但 profile_type=debug FAIL；**未进 OTA/未上官网** |

部署前备份：`/root/ota-backups/20261220-stable-20261220-093238/`（旧 mobile/legacy 清单、旧中英文页面）；`docs/ota-stable-release-20261220.md` §三记录 `MOBILE-OTA-LIVE=PASS` 36/36。

## 五、“新发现 P0/P1”与复审结论

- **本轮更新未发现新的 P0/P1**。`docs/ota-review-3-20261220.md` 无 P0/P1；`docs/ota-review-4-20261220.md` 的旧版 CH-A 纯净模式重试脚本 P1 已由 `tools/ota-cha-puremode-retest.ps1` 08:36 版修复（`FixedSerial` `:37-42`、`Assert-Unlocked` `:153`、`Find-ClickableButtonsByText` `:369`、`Find-LabeledSwitch` `:421`、点击前 `PureModeTouched=$true` `:536`、`-cne` `:783`）；实际 CH-A 最终安装由 LB 手动 Huawei ID 确认完成，纯净模式全程未触碰（`docs/it-v535b/ota-cha-puremode-retest/REPORT.md`）。
- 仍为 BLOCKED 的仅是 HarmonyOS 正式发布证书/profile；`docs/ota-harmony-release-build-20261220.md` §5–§7 已给出精确 FAIL 与所需材料。

## 六、交付建议 / 后续动作

1. **Android / Windows / 官网：已发布并回读 PASS，标记完成，保持线上不动。** Android 5.4.1 stable/legacy 与官网中/英文页已回读；Windows 5.4.1 `verify-release 4/4 PASS`、gateway 已落位 `releases/v5.4.1`（未切换/未重启）；mobile/legacy 清单仍 5.4.1。
2. **HarmonyOS：待 LB 提供 AGC release 材料**——release `.cer`、release `.p7b`（bundle `cn.easyssh.app`）、对应 `.p12` + keyAlias/keystore 口令/key 口令，或 AGC 登录由受控环境自动签名；重签后必须得到 `HAP-SIGN-RESULT=PASS profile_type=release` 才能进入 OTA/官网。
3. **可选 CH-B 小窗**：补验检查更新/自动检查 10s/官网跳转/Beta 切换/频率持久化，并观察重新上锁时 AlertDialog 的实际系统行为。
4. **交付整理**：处理工作区未提交改动（当前未 `git commit`/未 `git push`，本轮只更新本表）；补 Rust OTA 单测与 Android 运行重试等证据。

## 七、历史记录（保留）

- 2026-12-20 上午：Android stable 5.4.1 发布前，线上 mobile 为 stable=5.3.10 + beta=5.4.1（beta 清单 `f5fcddc4…f96406`，6387B），legacy 仍 5.3.10；stable/legacy 5.4.1 清单待批准。
- CH-A 历史：`docs/ota-cha-test-20261220.md` 记录检查/下载/SHA/预检/FileProvider 到安装器 PASS，系统安装初轮被“纯净模式增强防护”阻断；`docs/it-v535b/ota-cha-puremode-retest/REPORT.md` §二 保存第一轮（09:09–09:15）BLOCKED 记录；第二轮（09:23–09:31）LB 手动 Huawei ID 密码确认后安装成功，最终 PASS。
- CH-B 历史：2026-12-20 08:39 起窗口，LEAD 08:43 指令立即收尾；安装 debug HAP、未锁屏、OTA UI 基础项 PASS，检查更新/自动检查 10s/官网跳转 NOT_RUN；收尾 force-stop+Home+`bm clean -c -d`+`setmode 600`，HAP 保留。
- Harmony HAP 历史：debug HAP `a5ad82b5…8c9e`（18,606,443B）用于 CH-B 验证；更早 `bf3f708f…d461` 已作废；2026-12-20 晚新增 release 模式 HAP `836349cc…aff0e`（17,307,267B，release 构建但 debug profile），未发布。
- Windows 历史：第一次 intake（22:20–22:23）因 `sync.js` 删除 `/downloads/ops` 目录 `EISDIR` 与 `intake-release.sh` 未匹配 `EasySSH-gateway-*` 失败（exit 2，site-data 仍 5.3.10）；修复后 22:35–22:40 重跑 exit 0，gateway/source 补齐，verify-release 4/4 PASS（`docs/windows-release-build-20261220.md` §8–§10）。
- 历史“NO-GO”判定（stable 5.4.1 未发布、CH-A 系统安装阻断、Harmony 无 release 证书）已被 2026-12-20 09:32 后的 Android stable 发布、CH-A 最终 PASS、晚间 Windows/官网统一发布取代；Harmony 仍 BLOCKED。
