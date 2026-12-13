# EasySSH v5.3.9 P1 复评核验报告（recheck）

> 评审性质：**独立复评**——只读 `docs/review-v5.3.9.md`（原始判据）+ 代码本体 + `EasySSH/AGENTS.md` + 门禁脚本真实运行输出；
> **未读**任何整改交付回报、子代理自述、coord/inbox、EasySSH.md、变更说明类文档（清单见第 5 节）。
> 复核时间：2026-12-12 05:21–05:40（Asia/Shanghai）
> 复核方式：静态读实现 + 门禁脚本实跑；**未构建、未上真机、未改任何业务代码**。
> 基线：`android/app/build.gradle.kts:19 versionName=5.3.9`、`targetSdk=34`（`:17`）、`compileSdk=34`（`:12`）。

---

## 1. 总结论

**11 条全部闭环（P1-1 ~ P1-11 均判定「已修复」，0 条未闭环）。**

- 逐条实现核验：11/11 命中 review-v5.3.9.md 点名的文件与函数，改法与其「改法」段一致；
- 门禁实跑：`lint-harmony-clickable.py --list` → `G1 硬闸违规 0 处 / G2 风险清单 101 处`，`EXIT=0`；`lint-harmony-overlay-order.py` → `G1 overlay-order 违规 0 处`，`EXIT=0`；
- **但额外必查 D 未通过**：`@Builder` 按值传「状态」的写法仍存在 2 处（详见第 3 节 D 与第 4 节 N-1）；
- 另有 3 项非 P1 的新发现/遗留（全部 P2 级，不阻断，见第 4 节）。

即：**原 11 条 P1 可清零；不代表"无遗留"——D 项与 3 条 P2 建议随下一版一并收口。**

---

## 2. P1 逐条核验表

| P1 编号 | 结论 | 证据（file:line + 关键代码） | 备注 |
|---|---|---|---|
| **P1-1** 安卓前台服务权限 + 通知运行时申请 | **已修复** | `AndroidManifest.xml:14` `<uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC" />`；`:18` `POST_NOTIFICATIONS`；`:49` `android:foregroundServiceType="dataSync"`。`MainActivity.kt:64-68` `registerForActivityResult(ActivityResultContracts.RequestPermission())`；`:135-148` `maybeRequestNotificationPermission()`（API33+ 未授权且未问过才申请，`runCatching` 包住 launch，失败只记日志）。`TransferService.kt:29-43` `try { startForeground(ID_SERVICE, n, FOREGROUND_SERVICE_TYPE_DATA_SYNC) } catch (t) { NotifyCenter.reportServiceFailure(t); stopSelf(); }`。`NotifyCenter.kt:249-277` `startService` catch → `reportServiceFailure`；`EasySSHNav.kt:373-382` `serviceError` → `snackbar.showSnackbar(...)` 一次性消费 | 拒绝分支不崩溃：回调只 `putBoolean(KEY_NOTIF_PERM_ANSWERED, true)` + `Log.i`（`:66-67`）；`notifyProgress` 外层 `try/catch`（`NotifyCenter.kt:242-246`）。**真机后果（SecurityException 是否真触发）仍需 Android 14 设备取证** |
| **P1-2** 前台/普通通知同 ID | **已修复** | `NotifyCenter.kt:49` `ID_SERVICE = 0x5A01`、`:52` `ID_PROGRESS = 0x5A02`（两 ID 分离）；`:229-231` 注释+实现「先发终态（ID_PROGRESS），再 stopService」；`:243` 进度只走 `mgr.notify(ID_PROGRESS, ...)`。`TransferService.kt:53-58` `onDestroy()` 仅 `stopForeground(Service.STOP_FOREGROUND_REMOVE)`（只撤服务通知，不触碰 ID_PROGRESS、未用 DETACH） | 服务通知内容独立在 `NotifyCenter.serviceNotification()`（`:155-172`，无进度条、`setSilent(true)`） |
| **P1-3** handoff 导入竞态 + 空白表单 | **已修复** | `EasySSHNav.kt:489-494` `scope.launch { hostStore.upsert(rec); navController.navigate(Routes.terminalHost(rec.id)) }`（串行）；`HostEditScreen.kt:180` `val allHosts by store.hosts.collectAsState()`；`:192-209` `LaunchedEffect(hostId, allHosts)`，取不到时 `while (waitedMs < 2000 …) delay(100)` 复查，超时才 `snackbar.showSnackbar(hostMissingText)`（不再静默空表单）。`TerminalDestination` 侧 2s 兜底仍在 `EasySSHNav.kt:326-334` | handoff 路径已改为直达终端（`terminalHost`），`HostEditScreen` 侧另有二次兜底；`host_edit_load_failed` 四语齐备 |
| **P1-4** 安卓 handoff 弹层中文 / 按钮语义 / 字段丢失 | **已修复** | `HostListScreen.kt:446-536` 全部文案 `stringResource(R.string.handoff_*)`（`:457-462` 预取、`:484/492/497/507/514/530/533` 使用），无残留中文常量；`:528` `onImported(d)` 回传整份 `Handoff.Draft`。`EasySSHNav.kt:477-482` `authMode = when (draft.auth…) {"key"→PRIVATE_KEY …}`（auth 已消费）；`:493` `navigate(Routes.terminalHost(rec.id))` 真连接（不再只跳编辑页）。10 个 `handoff_*` 键在 `values / values-en / values-ko / values-zh-rTW` 各 10 条齐备 | `hasToken` 有意不落库，但已在弹层文案消费（`parsedWithToken`），语义不再悬空（`EasySSHNav.kt:484-485` 注释说明）；**「保存并连接」在二维码无凭据场景的后果见 N-3** |
| **P1-5** 安卓通知文案硬编码中文 | **已修复** | `NotifyCenter.kt:94-102` `s()/sf()` 走资源并回落常量；`:112-120` 频道名/描述用 `R.string.xfer_notif_channel_*`；`:155-172` 服务通知；`:214-225` 完成/暂停/失败标题与正文用 `xfer_notif_done/paused/failed_*`。`values/strings.xml:404-416`、`values-en:400-412`、`values-ko:399-411`、`values-zh-rTW:405-417` 各 13 个 `xfer_notif_*` | `appCtx==null` 回落常量、不再抛 `IllegalStateException`（P2-5 同时收口，`build()` 改为调用方传 `Context`，`:129`） |
| **P1-6** 鸿蒙 SFTP 面板入队不申请后台长时任务 | **已修复** | `TransferQueue.ets:309-336` `pump()` 在「取到首个 Queued 任务、置 Running 后」`await startXferBackground()`（332-336），为三条入队路径唯一收口；`SftpBrowse.ets:184-191` `aboutToAppear` 内 `bindXferContext(ctx)`；`TransferQueue.ets:455-461`、`TerminalPage.ets:1143` 同样绑定；`xfer-notify.ets:134-157` `startXferBackground()` 用 `backgroundTaskManager.startBackgroundRunning(ctx, DATA_TRANSFER, agent)` | `module.json5:20` `ohos.permission.KEEP_BACKGROUND_RUNNING`、`:29` `backgroundModes: ["dataTransfer","audioPlayback"]`（F-28 前置条件在）；`stopXferBackground` 在任务清空处释放 |
| **P1-7** 鸿蒙入队即宣称"下载/上传完成" | **已修复** | `TerminalPage.ets:2416-2420` 下载 `OK\|` 分支 → `this.sftpStatus = ✔ ${t('mobile.term.sftp.enqueued')}`（无 `sftp.done`、无 `0B`）；`:2492-2496` 上传同口径；`mobile.term.sftp.enqueued` 四语齐（`i18n.ets:315/606/895/1448`）。全文件 grep `sftp.done|uploadDone` 在入队路径 0 命中 | 完成态交回任务区/通知，与安卓 `SftpBrowseScreen`（只给队列入口）口径一致 |
| **P1-8** 鸿蒙 handoff 抛异常 + 错误码直出 | **已修复** | `handoff.ets:63-68` `try { map[k] = decodeURIComponent(v) } catch (e) { return 'encoding' }`；`:102-117` `handoffErrorKey()` → `mobile.handoff.err*`；`HostList.ets:250-256` `this.handoffMsg = ✘ ${t(handoffErrorKey(r))}`；`:267/293` 解析成功与 host 空同样走 `t()`。四语键 `errEmpty/errScheme/errAction/errEncoding/errHost` 各 4 条（如 `i18n.ets:331/620/909/1462`） | 错误码不再出现在 UI |
| **P1-9** 鸿蒙扫码接力弹层 + xferSection 全中文 | **已修复** | `HostList.ets:658-743`（title/hint/scan/pasteParse/fp/saveEdit）全部 `t()/tf()`，页面内非注释中文字面量仅剩图标/`✘` 判定字符（`:45/697/770/829/877-889`）；`TerminalPage.ets:3559-3616`（title/refresh/actPause/actResume/actCancel/empty）全部 `t()`；键位经 `mergeDict` 并入四语（`i18n.ets:2317-2328`），TW 段 `:1225-1238/1464` 齐备 | `TerminalPage` 另有自己的 `MOBILE_TERM_DICT`（P2-14 已知重复），不影响本项；`xfer-notify.ets` 通知文案仍中文（非 P1，见 4-Note） |
| **P1-10** 鸿蒙 Queued 行点"继续"无反应 | **已修复** | `TerminalPage.ets:3583-3591` `Running \|\| Queued` → 渲染「暂停」（`TransferHub.pause()` 对 Queued 直接置 Paused，`:163-173`）；`:3592-3598` 仅 `Paused` 渲染「继续」；`:3601-3608` 取消只给三可取消态。订阅改监听列表：`TransferQueue.ets:119-133` `listeners: (()=>void)[]` + `addListener/removeListener`，`:296-306` `notify()` 遍历副本；`TerminalPage.ets:1144-1151` 注册、`:1340-1342` 精确退订 | 单槽回调互相抹除的问题同时收口（`TransferQueuePage` 亦用独立回调 `:452-476`） |
| **P1-11** 门禁 lint 崩溃时 fail-open | **已修复** | `build-harmony-guarded.ps1:37-45` 先取 `$LASTEXITCODE`，非 0 直接 `exit 1`；`:48-57` `$g1/$g2` 用 `-1` 哨兵，任一 `<0` → 打印 `[BLOCKED]` 并 `exit 1`（不再默认 0 放行）；`:63-75` overlay-order 同样「解析不到计数即中止」。`lint-harmony-clickable.py:34` `_stream.reconfigure(encoding="utf-8")`。实跑：`G1 硬闸违规 0 处 / G2 风险清单 101 处`，`EXIT=0`；overlay `G1 overlay-order 违规 0 处`，`EXIT=0` | 旧 GBK 崩溃路径已被 reconfigure 消除；即使再崩，守卫按退出码 fail-closed |

---

## 3. 额外必查 A–E

### A. 安卓前台服务权限 + 通知运行时申请 → **通过**
- `AndroidManifest.xml:9` `FOREGROUND_SERVICE` 与 `:14` `FOREGROUND_SERVICE_DATA_SYNC` **同时具备**，且 `:49` 服务声明 `foregroundServiceType="dataSync"`；
- `POST_NOTIFICATIONS` 有**运行时申请**（非仅声明）：`MainActivity.kt:64-68` 注册 launcher、`:135-148` `maybeRequestNotificationPermission()` 在 `onCreate` `:77` 调用；
- 拒绝分支**不崩溃**：回调仅落 prefs 标志 + `Log.i`（`:65-68`）；launch 失败 `runCatching` 兜住（`:143-147`）；通知构建/发布失败 `try/catch`（`NotifyCenter.kt:242-246`）；前台服务启动失败转 `serviceError` → Snackbar（`EasySSHNav.kt:373-382`）。

### B. 安卓服务通知与进度通知 ID 分离 / onDestroy 只撤服务通知 → **通过**
- `ID_SERVICE=0x5A01`、`ID_PROGRESS=0x5A02`（`NotifyCenter.kt:49/52`），`startForeground` 只持 `ID_SERVICE`（`TransferService.kt:32/34`），进度/终态只发 `ID_PROGRESS`（`:243`）；
- `onDestroy` 仅 `stopForeground(STOP_FOREGROUND_REMOVE)`（`TransferService.kt:53-58`），未使用 `DETACH`、未触碰 `ID_PROGRESS`。

### C. 鸿蒙 `TransferQueue.pump()` 启动任务时申请后台长时任务（覆盖 SFTP 面板） → **通过**
- `TransferQueue.ets:326-336`：取到首个 Queued → 置 Running → `TransferQueue.notify()` → `await startXferBackground()` → 再发起 `sftpDownload/UploadResumable`；
- 三条入队路径（终端旧桥 `TerminalPage.ets:698/730`、SFTP 面板 `SftpBrowse.ets:317-343`、传输 Tab `TransferQueue.ets:135-159`）都经 `enqueue → pump()`，上下文由各页 `aboutToAppear` 绑定（`SftpBrowse.ets:191`、`TerminalPage.ets:1143`、`TransferQueue.ets:458`）。

### D. 鸿蒙 `@Builder xxx(label, selected: boolean, …)` 按值传状态 → **未通过（仍存在）**
- `HostEdit.ets:302` `sectionHead(idx: number, title: string, expanded: boolean)`，调用点 `:375` `this.sectionHead(0, t(...), this.expBasic)`、`:442` `(1, ..., this.expAuth)` —— `expanded` 是 `@State` 布尔快照；
- `Me.ets:1559` `toggleRow(title: string, sub: string, isOn: boolean, onChange)`，调用点 `:1463`（在 `@Builder groupList()` 内，传 `this.appLockOn`）、`:1679`（传 `this.appLockOn`）、`:2201`（传 `this.spaEncrypt`）—— 同为按值传状态，且属「`@Builder` 内嵌套调用 `@Builder`」的高风险形态（与 F-38② 同源）。
- 反例已整改的部分：`HostEdit.ets:343-345` 的 `chip(label, selected, onTap, mode)` 已删除并内联；`Me.ets:2165 authChip(label, val)`、`Tools.ets:967 typeChip(label, val)` 的 `val` 是常量、状态在 Builder **内部**读（`this.gwAuth`/`this.stepType`），写法合规。

### E. `tools/build-harmony-guarded.ps1` 计数不可解析时 fail-closed → **通过**
- `:37-45` 先判退出码（`$lintCode -ne 0` → `exit 1`）；
- `:48-57` `$g1/$g2` 初值 `-1`，用 `-match 'G1 硬闸违规 (\d+) 处'` / `'G2 风险清单 (\d+) 处'` 解析，任一 `<0` → `[BLOCKED]` + `exit 1`（注释明确"旧实现此时 $g1=0 会放行"）；
- overlay-order 门禁 `:67-75` 同样以 `-1` 哨兵 + 解析失败即中止。

---

## 4. 新发现（均 P2，不阻断；建议下版收口）

| 编号 | 级别 | 问题 | 证据 | 建议 |
|---|---|---|---|---|
| **N-1** | **P2** | 鸿蒙 `@Builder` 仍按值传状态（必查 D 的具体化）：`HostEdit.sectionHead(expanded)`、`Me.toggleRow(isOn)`；后者在 `@Builder groupList()` 内嵌套调用，属 F-38② 同型高危形态 | `HostEdit.ets:302/375/442`；`Me.ets:1458-1465/1559/1679/2201` | 按 AGENTS「同型自查」：展开态箭头内联读 `this.expBasic`；`toggleRow` 的 `isOn` 改为子组件 `@Prop` 或内联 `Toggle`。是否造成可见 stale UI 未在真机取证（静态判定） |
| **N-2** | **P2** | 安卓 handoff 导入仍把**硬编码中文 + 指纹**写进持久化 `comment`（备注）字段：`comment = "扫码接力 · " + fingerprint`。后果①非中文用户备注变中文；②指纹经 WebDAV 同步污染备注语义（review D-① 未整改），且鸿蒙侧已改为 `t('mobile.handoff.note')`、不再写指纹 → 双端口径不一致 | `EasySSHNav.kt:482`；对照 `HostList.ets:304-305` | 改 `R.string.handoff_note`（四语）+ 指纹不进备注（仅预览） |
| **N-3** | **P2** | 「保存并连接」在**无凭据**场景必然首次认证失败：二维码按设计不含密码/密钥（`handoff.ets:14-16`），导入记录 `secretRef` 为空即 `navigate(terminalHost)`；`TerminalScreen` 无凭据输入入口（仅 命令输入/E10 输入框、查找条，`TerminalScreen.kt:452-506`），终端菜单也无「编辑主机」项（`:263-303`）→ 用户须退回列表再编辑才能连上 | `EasySSHNav.kt:489-493`；`Handoff.kt` / `handoff.ets` 无凭据字段；`TerminalScreen.kt:263-303/452-506` | 按钮改「保存并编辑」，或连接失败态给「补录凭据」入口（P1-4 两个可选改法里选了后者但缺凭据补录闭环） |

**遗留非 P1 项（与上轮 review 同结论，未整改，供参考）**
- 鸿蒙通知文案仍硬编码中文：`xfer-notify.ets:52-79`（review B-① 未变）；
- `TerminalPage.ets:3623` `.visibility(this.xferTick >= 0 ? Visible : Visible)` 恒真（P2-22 未变）。

---

## 5. 评审方法说明（实际读取 / 实跑清单）

**判据来源（只读这两份 + 真跑输出）**
- `docs/review-v5.3.9.md`（165 行，P1-1~P1-11 判据）
- `EasySSH/AGENTS.md`（项目规范：`@Builder` 禁按值传状态、构建串行、门禁口径等）

**逐文件实读（代码本体）**
- 安卓：`android/app/src/main/AndroidManifest.xml`(64)、`MainActivity.kt`(156)、`notify/NotifyCenter.kt`(296)、`notify/TransferService.kt`(60)、`ui/EasySSHNav.kt`(296-499、全文行数)、`ui/pages/HostEditScreen.kt`(170-239)、`ui/pages/HostListScreen.kt`(430-559)、`ui/pages/TerminalScreen.kt`(440-509、菜单 263-303)、`bridge/TerminalWebBridge.kt`(credential 相关行)、`app/build.gradle.kts`(version/SDK 行)
- 鸿蒙：`common/handoff.ets`(117)、`common/xfer-notify.ets`(172)、`pages/TransferQueue.ets`(110-239、280-389、448-477)、`pages/TerminalPage.ets`(1144-1157、2400-2439、2480-2509、3540-3649)、`pages/HostList.ets`(handoff 段 238-312、646-743)、`pages/HostEdit.ets`(295-444)、`pages/SftpBrowse.ets`(180-204)、`pages/Me.ets`(1454-1483、1555-1604、2160-2204)、`common/i18n.ets`(1495-1564、1690-1759、2317-2328 + 键位 grep)、`module.json5`(权限/backgroundModes)、`entryability/EntryAbility.ets`(通知授权)
- 工具：`tools/build-harmony-guarded.ps1`(146 全文)、`tools/lint-harmony-clickable.py`(输出/编码相关行)
- 资源：`res/values*/strings.xml` 四语 `xfer_notif_*`(13×4) 与 `handoff_*`(10×4)、`host_edit_load_failed` 四语

**实跑命令与真实输出（引用）**
- `python tools/lint-harmony-clickable.py --list` → 结尾 `=== G1 硬闸违规 0 处 …===` / `=== G2 风险清单 101 处 …===`，`EXIT=0`（本轮控制台为 GBK 代码页仍正常输出，佐证 `reconfigure(utf-8)` 生效）
- `python tools/lint-harmony-overlay-order.py` → `=== G1 overlay-order 违规 0 处 …===`，`EXIT=0`
- `git status --porcelain`（277 行）、`git diff --stat`（核对本轮确有代码改动，非仅注释）

**明确未读（禁读材料，按指令回避）**
- `coord/inbox/EasySSH.md`、任何"整改交付回报/子代理自述/变更说明"文本、`EasySSH.md`；
- `docs/release-notes-v5.3.9.md`、`docs/mobile-*.md` 结论型文档、`docs/clickable-risk-inventory.md` / `docs/android-inset-risk-inventory.md`（虽为门禁输出目标，未以其内容作为判据）；
- 未运行构建、未占用真机通道。

**本次未覆盖（沿用上轮口径）**
- 真机行为（通知是否到达、前台服务切后台存活、ScanKit 回调、360dp 小屏挤压）；
- 安卓 13/14 运行时后果（`SecurityException` 是否真触发）；
- 编译验证（按要求不构建）。
