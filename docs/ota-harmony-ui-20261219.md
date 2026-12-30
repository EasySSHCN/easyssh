# EasySSH HarmonyOS OTA UI 接入统一 mobile 清单（M3-HarmonyOS-UI，2026-12-19）

- 范围：仅改 HarmonyOS ArkTS / `.d.ts` / i18n；未改 Rust、Android、发布脚本；未构建 HAP、未连真机、未联网。
- 依据：M0 报告 §5（`docs/ota-m0-manifest-harmony-baseline-20261219.md`）、M3-HarmonyOS-Rust 新增 `ota_check_mobile`（`crates/easyssh-ohos/src/ota.rs:1035`）。

## 一、改动文件

| 文件 | 改动 |
|---|---|
| `harmony/entry/src/main/ets/pages/Me.ets` | 官方固定源、隐藏 URL/公钥编辑、`otaCheckMobile` 调用、installId/channel/apiVersion 来源、Beta 开关、验签结果分支、新版本弹窗改为“前往官网下载”、移除应用内 HAP 下载与命令行安装指引 |
| `harmony/entry/src/main/ets/easyssh-napi.d.ts` | 新增 `otaCheckMobile(manifestUrl, curVersion, curVersionCode, installId, channel, apiVersion): Promise<string>`；旧 `otaCheck`/`otaDownload` 声明保留兼容 |
| `harmony/entry/src/main/ets/common/i18n.ets` | 四语（zh-TW/zh-CN/en/ko）新增键：`otaOfficialSource`、`otaGoOfficial`、`otaRolloutExcluded`、`otaBetaChannel`、`otaBetaSub`、`otaVerifyFailed`、`otaOpenFailed`；更新 `otaServerSub`、`otaNoteAbout` 文案 |
| `harmony/entry/src/main/ets/common/i18n.pseudo.ets` | 同步新增 7 个键，更新 2 个既有键占位串 |
| `docs/ota-harmony-ui-20261219.md` | 本记录 |

未删除的旧 i18n 键（`otaUrl`/`otaPubkey`/`otaSave`/`otaDownload`/`otaGuideTip` 等）仅作为历史词条保留在词典中，UI 不再引用；旧 `otaDownload`/`otaCopyCmd`/`otaGuideDialog` 方法与相关状态已从 `Me.ets` 移除。

## 二、调用链与参数来源

```
设置 → 我的 → 升级/反馈/关于 → 检查更新
  → checkUpdate()
     curVer  = appVersionName()   // bundleManager.getBundleInfoForSelfSync().versionName（失败回落 bridgeMod.version()）
     curCode = appVersionCode()   // bundleManager.getBundleInfoForSelfSync().versionCode（失败 0）
     installId = otaInstallId()
     channel   = otaChannel === 'beta' ? 'beta' : 'stable'
     apiVer    = otaApiVersion()
  → bridgeMod.otaCheckMobile(OTA_MANIFEST_DEFAULT, curVer, curCode, installId, channel, apiVer)
     OTA_MANIFEST_DEFAULT = https://easyssh.cn/ota/mobile/manifest.json（固定官方源，无 UI 编辑入口）
  → Rust: GET manifest.json + manifest.json.sig → 先验签原始字节再解析 → 平台/API/ABI/渠道/versionCode/minVersion/灰度
  → 解析 OtaMobileInfo：
     signatureVerified !== true → 提示“签名校验未通过，已中止更新”（绝不显示已是最新）
     updateAvailable=false 且 rolloutExcluded=true → 提示“当前版本尚未对您开放（灰度未命中）”
     updateAvailable=false 其他 → 提示“已是最新版本（当前版本）”
     updateAvailable=true → 填充 version/versionCode/notes/publishedAt/size → 弹出新版本对话框
```

- `installId`：`mePrefs` 键 `me.ota.installId`；缺失时调用系统 `util.generateRandomUUID(true)` 生成并 `putSync` + `flush` 持久化；不打印、不上报（Rust 回包不回传）。`@kit.ArkTS` 的 `util` 在本工程 `securestore.ets`/`GatewayBridge.ets` 等已使用，SDK 声明确认 `generateRandomUUID(entropyCache?: boolean): string`。
- `channel`：`mePrefs` 键 `me.ota.channel`，默认 `stable`；OTA 面板 Beta 开关（`toggleRow` kind=`otaBeta`）写 `'beta'`/`'stable'`；Rust 侧 beta 请求可同时接受 stable 变体。
- `apiVersion`：`deviceInfo.sdkApiVersion`（`@kit.BasicServicesKit`，SDK 声明为 `const sdkApiVersion: number`，非硬编码）；异常/非正值时保守返回 `0`（结果无匹配变体，不会误报更新）。
- `OTA_MANIFEST_DEFAULT` 已从 `/ota/harmony/manifest.json` 切到 `/ota/mobile/manifest.json`；旧 `me.ota.url` / `me.ota.pubkey` 不再读取/生效，清单地址与联调公钥输入框、保存按钮已移除；旧 Rust `otaCheck` 不再由 UI 调用。

## 三、更新弹窗新行为

- 内容：版本（`otaNewVersion {0}`）、大小（`otaSizeLabel` + `fmtSize`）、`publishedAt`、更新说明（`otaNotes`，可滚动）。
- 按钮：
  - “稍后”：关闭弹窗；
  - “前往官网下载”：`OTA_DOWNLOAD_PAGE = https://easyssh.cn/download.html`，经 `UIAbilityContext.openLink(...)` 打开系统浏览器，由用户经系统确认侧载；失败 toast `mobile.me.otaOpenFailed`。
- 不再展示/复制 `hdc install` 命令，不再在应用内下载 HAP，不再展示安装指引对话框；`Me.ets` 中 `hdc`、`hdc install`、`otaDownload(`、可编辑 URL/公钥输入均已为 0 命中（注释也不含 `hdc`/旧 URL 变量）。
- 预留 `updateManager`：仅在 `Me.ets` 注释中说明“上架且签名一致后可在 updateManager 路径替换检查/提示”，未引入任何未上架 API；后续接入时新增 feature flag/分支即可。

## 四、i18n 校验（项目现成脚本）

命令（`EasySSH/` 下）：

```
powershell -ExecutionPolicy Bypass -File scripts\check-i18n-parity.ps1
```

结果摘要：

```
i18n.ets final ZH=563 TW=563 EN=563 KO=563
[ OK ] TW: full parity with ZH
[ OK ] EN: full parity with ZH
[ OK ] KO: full parity with ZH
[ OK ] term.tw: full parity with zh
[ OK ] term.en: full parity with zh
[ OK ] term.ko: full parity with zh
RESULT: ALL GREEN (i18n.ets ZH/TW/EN/KO + MOBILE_TERM_DICT four-segment parity)
```

## 五、静态自查

- `Me.ets` grep：`hdc install`=0、`hdc`=0、`otaCheck(`=0、`otaDownload(`=0、`input2(...ota...)`=0；`otaCheckMobile(` 命中 3 处（注释接口名、链路注释、实际调用 `:1297`）。
- `d.ts` 参数顺序与 Rust `ota_check_mobile(manifest_url, cur_version, cur_version_code, install_id, channel, api_version)` 一致：`(manifestUrl, curVersion, curVersionCode, installId, channel, apiVersion)`。
- i18n 新键在 `i18n.ets` 四语各命中 4 次（字典定义 + 三处/多处语言段合计 4 段），pseudo 已同步。

## 六、自动检查与频率设置（复审 P2-2 补做，2026-12-20）

- 新增共享模块 `harmony/entry/src/main/ets/common/otaAuto.ets`（Me 手动检查 / Index 启动自动检查共用）：
  - 偏好键：`me.ota.installId`、`me.ota.channel`、`me.ota.autoPolicy`（`startup|daily|weekly|off`，默认 `daily`）、`me.ota.lastCheckAt`（epoch millis，仅成功检查后写）；统一 `OTA_PREF_NAME='mobile_me'`。
  - `otaGetInstallId`（`util.generateRandomUUID(true)` 首次生成并持久化）、`otaGetApiVersion`（`deviceInfo.sdkApiVersion`，异常保守返回 0）、`otaGetCurrentVersion`（`bundleManager` 实读）、`otaGetChannel/otaSetChannel`、`otaGetAutoPolicy/otaSetAutoPolicy`、`otaGetLastCheckAt/otaSetLastCheckAt`、`otaIsAutoDue`、`otaIsRetryableError`、`otaTruncateNotes`、`otaSleep`。
  - `otaIsAutoDue`：`off`→false；`startup`→true；`last<=0`（从未检查）→true；`now<last`（时钟回拨）→true（保守允许）；`daily` 距上次≥24h；`weekly`≥7d。
  - `otaIsRetryableError`：仅 `OTA_NET|` 可重试；`OTA_SIG|`/`OTA_FORMAT|`/`OTA_VERSION|`/`OTA_ARG|` 等永久错误不重试。
- `Index.ets` 启动自动检查：
  - `aboutToAppear()` 末尾（`:102`）调用 `scheduleOtaAutoCheck()`：仅冷启一次，`setTimeout(..., 10000)`；`aboutToDisappear()`（`:105`）`clearTimeout` 并置销毁标记。
  - `runOtaAutoCheck()`（`:136`）：读取 `mePrefs('mobile_me')` → `otaGetAutoPolicy` + `otaGetLastCheckAt` → `otaIsAutoDue` 未到期跳过 → `bridgeMod.otaCheckMobile(OTA_MANIFEST_DEFAULT, curVer?, curCode?, installId, channel, api)` → 成功（RPC 返回且 JSON 解析成功）后 `otaSetLastCheckAt(prefs, Date.now())`，失败不写；重试最多 3 次（`backoffMs=[0,1000,2000]`，`:163-167`），仅 `OTA_NET|` 重试；每次尝试前检查 `this.locked`/`this.otaDestroyed`。
  - 锁屏/未解锁：定时器到期时若 `this.locked` 直接丢弃本次自动检查；异步返回后若已上锁/销毁也不弹窗（不绕过启动锁，采用“丢弃”策略）。
  - 发现更新（`signatureVerified===true && updateAvailable===true`）且未锁屏/未销毁 → `AlertDialog.show`（`:200-230`）：标题 `tf('mobile.me.otaNewVersionTitle',[version])`（“发现新版本 vX”），消息为 `notes` 截断 400 字符（空则显示“更新说明”），按钮“前往下载”（主按钮，`ctx.openLink(OTA_DOWNLOAD_PAGE)`）与“稍后”（次按钮）。
  - 未打印 installId（仅用于本地偏好与 NAPI 入参）；`Index.ets` 中无 `installId` 日志。
- `Me.ets` 频率 UI：OTA 面板在 Beta 开关下方新增四档单选列表（`ForEach(OTA_AUTO_POLICIES)`，`:2646-2672`，每项 48vp 行 + 选中圆点，`Row.onClick` 路径），选择即 `setOtaAutoPolicy()` 写回 `me.ota.autoPolicy`；`loadAll()` 读取 `otaGetAutoPolicy`；手动“检查更新”成功后也 `markOtaChecked()` 写 `me.ota.lastCheckAt`（`:1309`，供自动检查节流；失败不写）。
- i18n 新增 7 个键（四语 + pseudo）：`otaAutoPolicy`、`otaAutoStartup`、`otaAutoDaily`、`otaAutoWeekly`、`otaAutoOff`、`otaNewVersionTitle`、`otaGoDownload`。

### i18n 校验（补做后复跑）

```
powershell -ExecutionPolicy Bypass -File scripts\check-i18n-parity.ps1
i18n.ets final ZH=570 TW=570 EN=570 KO=570
[ OK ] TW: full parity with ZH
[ OK ] EN: full parity with ZH
[ OK ] KO: full parity with ZH
...
RESULT: ALL GREEN (i18n.ets ZH/TW/EN/KO + MOBILE_TERM_DICT four-segment parity)
```

### HAP 构建验证（tools\build-harmony-guarded.ps1，单构建）

- 门禁：G1 可点性违规 **0**、G1 overlay-order 违规 **0**（扫描 29 个 .ets / 9 个 Stack 块 / 解析错误 0）、G2 风险清单 99 处（不阻断）。
- 构建：`hvigorw assembleHap` **BUILD SUCCESSFUL in 41 s 60 ms**（17 executed / 16 up-to-date；ArkTS 编译 19.5s、SignHap 4.1s）。
- 产物：`harmony/entry/build/default/outputs/default/entry-default-signed.hap`
  - size = **18,599,045 bytes**
  - time = **2026-12-20 08:20:53**
  - sha256 = **c6956c69f4ad7fe8ded25d42a1ccd9f907eccb4dd11c9f778c0df78169ea4430**
- 说明：编译仅产生既有 warning（含 `AlertDialog`/`show` deprecated 提示）；无编译错误。未安装、未连真机、未发布。

### 第 3 轮复审 P2 修复（2026-12-20）

1) **锁屏 10s 后保留 pending，解锁回调补查**（`Index.ets:77-79, 121-128, 148-150, 183-185, 199-201, 428-434`）
   - 新增 `otaAutoPending`；10s 定时器到期若 `locked` → 置 `otaAutoPending=true` 并 return（不绕过启动锁，不做网络请求）。
   - `Lock.onUnlocked` 回调先 `locked=false`，若 `otaAutoPending && !otaDestroyed` → 清 pending 并立即 `runOtaAutoCheck()`；仍先读 `me.ota.autoPolicy` + `otaGetLastCheckAt` 做 `otaIsAutoDue` 判定（off/未到期跳过），并受 `otaAutoRunning` 防重入保护。
   - 检查/重试中途上锁同样置 pending 并停止重试；成功返回时若已上锁则不弹窗并置 pending，解锁后按 policy 再判定。
2) **`lastCheckAt` 写入前再次校验 `signatureVerified===true`**（`Index.ets:191-199`；`Me.ets:1304-1309`）
   - Index：解析 JSON 后若 `info.signatureVerified !== true` → 记 warning 并 return（不写时间、不弹窗、不重试）；仅 `=== true` 才 `otaSetLastCheckAt`，之后 `updateAvailable===true` 才弹窗。
   - Me：手动检查已有 `if (info.signatureVerified !== true) { toast; return; }` 守卫，`this.markOtaChecked()` 仅在其后调用；失败/catch 路径不写。
   - 保持仅 `OTA_NET|` 3 次重试（1s/2s 退避）、永久错误不重试；频率四档与四语 i18n 不变。
3) **重新上锁时的弹窗处理（限制记录）**（`Index.ets:232-244`）
   - `AlertDialog.show`（全局 API）返回 void，未提供可靠关闭句柄；未采用私有/不安全绕行，**保留为已知限制**：`onRelock` 置 `locked=true` 时不会主动关闭已显示的 AlertDialog，是否覆盖锁屏取决于系统行为（需真机确认）。
   - 缓解措施：弹窗主按钮“前往下载”的 `action` 首行检查 `if (this.locked || this.otaDestroyed) return;`，重新上锁/销毁后点击不再打开官网下载页；“稍后”仅关闭弹窗。后续若迁 `promptAction`/`UIContext.openCustomDialog` 可持有 dialogId 实现可靠关闭。

**补做后 i18n 校验**
```
powershell -ExecutionPolicy Bypass -File scripts\check-i18n-parity.ps1
i18n.ets final ZH=570 TW=570 EN=570 KO=570
[ OK ] TW: full parity with ZH
[ OK ] EN: full parity with ZH
[ OK ] KO: full parity with ZH
RESULT: ALL GREEN (i18n.ets ZH/TW/EN/KO + MOBILE_TERM_DICT four-segment parity)
```

**第 3 轮 P2 修复后 HAP 构建（tools\build-harmony-guarded.ps1，单构建）**
- 门禁：G1 可点性违规 0、G1 overlay-order 违规 0（29 .ets / 9 Stack / 解析错误 0）、G2 风险 99（不阻断）。
- 构建：**BUILD SUCCESSFUL in 25 s 360 ms**（17 executed / 16 up-to-date）。
- 产物：`harmony/entry/build/default/outputs/default/entry-default-signed.hap`
  - size = **18,606,443 bytes**
  - time = **2026-12-20 08:29:22**
  - sha256 = **a5ad82b52271d3fb89aecbfafb013ee84bee13a69ed56f8e346694acbad28c9e**

## 七、未做项（留待后续）

1. 未构建 HAP（按要求），未运行 ArkTS 编译器/DevEco 构建，因此未做真实编译验证；建议下次构建 `hvigorw assembleHap` 时确认 `util.generateRandomUUID`、`deviceInfo.sdkApiVersion`、`ctx.openLink` 的 ArkTS 类型检查通过。
2. 未连真机（CH-B 未申请），未实测点击“检查更新”/“前往官网下载”/系统浏览器跳转与侧载流程。
3. 未实现自动检查（启动延迟检查/每日一次/频率设置）；当前仍为手动“检查更新”按钮。
4. 未接入 `updateManager`（上架延后，按 LB 2026-12-19 拍板）；未引入 AppGallery API/权限。
5. 未实现 Beta 设置项隐藏入口（当前 OTA 面板直接可见 Beta 开关；如需隐藏可后续移入开发者选项）。
6. 未修改旧 i18n 未用键、未清理旧 Rust `ota_check`/`ota_download` 导出（d.ts 保留旧声明兼容）。
