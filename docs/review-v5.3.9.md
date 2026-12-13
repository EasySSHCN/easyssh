# EasySSH v5.3.9 第三方独立复审报告

> 评审性质：**独立复审**（未读实现方自述、未读历史交付结论，只读代码 + 项目规范 + 真实门禁输出）
> 评审时间：2026-12-12 01:20–01:55（Asia/Shanghai）
> 评审方式：只读静态评审（未构建、未上真机、未改任何业务代码）
> 版本基线：`git log` 顶点 `781bca9 release: v5.3.2`；本版改动=工作区未提交的 56 个已跟踪文件 + 217 项未跟踪产物；
> `android/app/build.gradle.kts:19 versionName=5.3.9` / `harmony/AppScope/app.json5:6 versionName=5.3.9` 一致。

---

## 1. 结论

**不通过** —— 无 P0，但有 11 项 P1：其中「安卓前台服务权限缺失 + 通知权限从不申请」会让"切后台继续传输"在 Android 13/14 上静默失效，「鸿蒙 SftpBrowse 入队不启动后台长时任务」让 6.4.6 硬需求只覆盖一条边缘路径，「入队即显示下载/上传完成」「Queued 行点『继续』无反应」属于本项目明令禁止的"有入口但静默失效"，另有 4 处新增 UI 完全硬编码中文，直接违反 design §5.4/§5.5 的四语硬需求。

修完 P1 后可复审转"通过"（多数为十行内改动）；不需要回退设计。

---

## 2. 评分表

| 维度 | 分数 | 扣分理由（文件:行号） |
|---|---|---|
| **A 正确性** | **3 / 5** | ①鸿蒙 SFTP 入队成功即报"下载/上传完成"（`TerminalPage.ets:2403-2406`、`2481-2484`）；②`xferSection` 对 Queued 行渲染"继续"，而 `TransferHub.resume()` 只处理 Paused → 点击零状态变化（`TransferQueue.ets:176-186`）；③安卓前台通知与普通通知共用 `NOTIF_ID`，`onState()` 先 notify 再 `stopService`，服务销毁会连带撤掉"已暂停/失败"通知（`NotifyCenter.kt:32、144-149`）；④handoff 导入 `upsert` 与导航无同步，且`HostEditScreen:183-185` 只读一次快照不重试 → 竞态时整页空白（`EasySSHNav.kt:458-459`）；⑤`decodeURIComponent` 无捕获，非法百分号转义直接抛（`handoff.ets:60`）。加分项：F-32 清屏改为回读判定、F-33 入队拒绝显式失败、F-34 底部手势安全区、F-03 connectJob 复位，均为正确修复。 |
| **B 一致性** | **2 / 5** | ①通知文案双端各写一份且都不接 i18n（`NotifyCenter.kt:31/41-43/108-143` vs `xfer-notify.ets:52-79`）；②handoff 校验强度不一致：安卓 `runCatching` 解码 + NUL/空判定，鸿蒙无捕获、私钥导入也不判 NUL（`Handoff.kt:49` vs `handoff.ets:60`；`HostEditScreen.kt:768` vs `HostEdit.ets:147-154`）；③E6 能力不一致：鸿蒙有 ScanKit 真扫码，安卓只有"粘贴"却仍叫"扫码接力"（`HostListScreen.kt:440-520`）；④字节格式化四份实现、口径不同（`NotifyCenter.kt:184-189`、`xfer-notify.ets:39-50`、`TransferQueue.ets:92-107`、`TerminalPage.ets` `fmtB`）；⑤`updatedAt` 安卓是长整型 ms、鸿蒙 HostRecord 才补上，老数据均为 0。 |
| **C 健壮性** | **3 / 5** | 明显进步：清屏/列本地/私钥导入/入队拒绝都有可读错误与日志（`TerminalPage.ets:1822-1845`、`2422-2445`、`HostEdit.ets:107-175`、`HostEditScreen.kt:140-160`）。仍存在静默路径：①`NotifyCenter.startService` 被系统拒绝时吞异常只退化通知（`NotifyCenter.kt:166-174`）；②`startXferBackground` 失败只打 warn、用户无感（`xfer-notify.ets:154-156`）；③`xferSection` 不订阅 `TransferHub.onChanged`，进度不点"刷新"就不动（`TerminalPage.ets:3544-3600` vs `TransferQueue.ets:278-282` 单槽回调）；④反馈页"附日志"开关不附任何日志却照样拼进复制文本（`FeedbackScreen.kt:215-248`）。 |
| **D 安全与隐私** | **3 / 5** | 合格面：二维码不含密码（`Handoff.kt:6-9`、`handoff.ets:13-16`）；私钥导入双端都有 ≤64KB + 头标识校验；日志只打字节数不打密钥。扣分：①扫码接力的指纹被写进 `note` 备注字段（`HostList.ets:296`、`EasySSHNav.kt:456`），会被 WebDAV 同步到桌面端并污染备注语义，应独立字段或仅预览；②`Handoff.Draft.hasToken` 全仓无消费者、`auth` 被丢弃，字段语义悬空（`Handoff.kt:22-23、67-68`）；③`VISIBILITY_PUBLIC` + 文件名明文（`NotifyCenter.kt:85`）会在锁屏暴露远端路径。 |
| **E 可维护性** | **3 / 5** | 注释质量高（普遍解释"为什么"，如 F-32/F-33/F-34、`build-harmony-guarded.ps1` 头注释）。但重复严重：`mt()` 在 5 个文件各一份（`TerminalPage.ets:313`、`TransferQueue.ets:35`、`Me.ets:41`、`Tools.ets:30`、`SftpBrowse.ets:37`）；队列 UI 两份（`TransferQueuePage` 与 `TerminalPage.xferSection`）；两份通知实现逻辑各写一遍；`xfer-notify.ets:114-121` 的 TODO 与 123 行起已实现的代码自相矛盾；`HostList.ets:743` 注释称"扫码接力按里程碑后接入"而功能已在 638 行实现。 |
| **F 规范符合** | **2 / 5** | 做到：点击可点性 `<Text>.onClick → Row{Text}.onClick` 全面改造且 `lint-harmony-clickable.py` 实测 G1=0；F-34 用 `navigationBarsPadding()+24dp` 加固；`app-debug.apk`(12-12 01:14:01) / `entry-default-signed.hap`(12-12 01:17:35) 均晚于最后源码改动（`EasySSHNav.kt` 01:09:25 / `TerminalPage.ets` 22:37）。违反：①**四语硬需求**（design §5.4/§5.5）在 4 处新增 UI 未落实——安卓 handoff 弹层全中文、安卓通知全中文、鸿蒙扫码接力弹层全中文、鸿蒙 xferSection 全中文；②伪本地化产物未重生成（`values-en-rXA/strings.xml` 312 key vs `values/strings.xml` 354 key，新文案无伪语言覆盖）；③`build-harmony-guarded.ps1` 门禁解析失败时**默认放行**（见 P1-11）；④仓库根残留 `hs_err_pid14368.log`、20+ `gradle-*.log`、`build-rust-core.log` 等未跟踪构建日志污染 `git status`；⑤AGENTS.md:114 要求"构建前确认无并发 hvigor/gradle"，`build-harmony-guarded.ps1` 未做该检查。 |
| **合计** | **16 / 30** | |

---

## 3. 必须修复项

### P0（阻断发布）
无。

### P1（11 项，发布前必须清零）

**P1-1 安卓：前台服务类型权限缺失 + 通知权限从不申请（"切后台继续传输"静默失效）**
- `android/app/src/main/AndroidManifest.xml:6-16` 只声明 `INTERNET/ACCESS_NETWORK_STATE/FOREGROUND_SERVICE/POST_NOTIFICATIONS/USE_BIOMETRIC/REQUEST_INSTALL_PACKAGES`，**没有 `FOREGROUND_SERVICE_DATA_SYNC`**；而 `:37-40` 已声明 `android:foregroundServiceType="dataSync"`，`targetSdk=34`（`build.gradle.kts:18`）。
- `TransferService.kt:26-30` 在 API 29+ 调 `startForeground(id, n, FOREGROUND_SERVICE_TYPE_DATA_SYNC)`；Android 14 上缺该权限会抛 `SecurityException`。
- `NotifyCenter.kt:166-174` 捕获后**静默**退化为普通通知 → 后台传输照旧被系统回收。
- 全仓 grep 无 `POST_NOTIFICATIONS` 运行时申请（`MainActivity.kt:44-52` 只做 `NotifyCenter.init`）→ Android 13+ 通知默认被拒，与鸿蒙 F-29 同型。
- 改法：manifest 补 `<uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC"/>`；`MainActivity` 在 API 33+ 用 `registerForActivityResult(ActivityResultContracts.RequestPermission())` 首启申请 `POST_NOTIFICATIONS`；`NotifyCenter.startService` 失败时把原因接到 UI（Snackbar）而不是只吞掉。

**P1-2 安卓：前台通知与普通通知同 ID，暂停/失败通知会被服务销毁连带撤销**
- `NotifyCenter.kt:32 NOTIF_ID = 0x5A01`（前台服务与普通通知共用）；`:144-149` 先 `notify()` 再 `stopService()`。
- 平台语义：服务被 `stopService` 销毁时会撤销其前台通知，同一 ID 的新通知一并消失 → "传输已暂停/失败"3 秒可见窗口都可能看不到。
- 改法：`TransferService.onDestroy()` 调 `stopForeground(STOP_FOREGROUND_DETACH)` 保留通知；或前台/普通拆成两个 ID（`0x5A01/0x5A02`）。

**P1-3 安卓：handoff 导入竞态 + 空白表单**
- `EasySSHNav.kt:458-459`：`scope.launch { hostStore.upsert(rec) }` 与紧随其后的 `navController.navigate(Routes.hostEdit(rec.id))` 无先后保证。
- `HostEditScreen.kt:183-185`：`LaunchedEffect(hostId)` 只读一次 `store.hosts.value`，取不到就 `return`，**不重试、不提示** → 竞态命中时打开的是全空表单，用户以为导入失败。
- 这正是 F-35 在 `TerminalDestination`（`EasySSHNav.kt:324-332` 已加 2s 等待重试）修过、但本路径没修的同型缺陷。
- 改法：`scope.launch { upsert(rec); navController.navigate(...) }` 串行；`HostEditScreen` 改成 `collectAsState` 后按 id 派生（与 `TerminalDestination` 一致）。

**P1-4 安卓：handoff 弹层全中文 + 按钮文案与行为不符 + 字段丢失**
- `HostListScreen.kt:454、459、482、492、499、515、518`：`"已解析…" "内容为空" "粘贴" "解析" "指纹 …" "保存并连接" "取消"` 全部硬编码中文（同文件其它位置一律 `stringResource`）。
- `:515` 按钮写"保存并连接"，但 `EasySSHNav.kt:459` 只跳编辑页、不建立连接 → 承诺未兑现。
- `onImported(name, host, port, user, fp)` 丢弃 `Draft.auth` / `Draft.hasToken`（`Handoff.kt:22-23`）→ 二维码里 `auth=key` 的用户导入后静默变成口令认证。
- 改法：全部改 `R.string.*`（四语同步，`values-en/values-zh-rTW/values-ko` 已有 354 条同集合可循）；按钮改「保存并编辑」或真的走 `Routes.terminalHost(...)`；`onImported` 增补 `auth`/`hasToken` 并在编辑页预置认证方式，或从 `Draft` 删除这两字段避免悬空语义。

**P1-5 安卓：传输通知文案硬编码中文**
- `NotifyCenter.kt:31`（频道名"传输进度"）、`:41-43`（"EasySSH 传输 / 准备中…"）、`:108-143`（完成/暂停/失败/任务数）——全部中文常量，四语设备上仍显示中文。
- 改法：`appCtx?.getString(R.string.xfer_notif_*)`，四个 `values*/strings.xml` 补键（注意 `appCtx` 为 null 时（service 重建）要回落常量，`build()` 目前会 `throw IllegalStateException`，见 P2-5）。

**P1-6 鸿蒙：SFTP 面板入队不启动后台长时任务（6.4.6 硬需求只覆盖边缘路径）**
- `xfer-notify.ets:129-157` 的 `bindXferContext/startXferBackground` 仅在旧桥路径 `TerminalPage.ets:700-701、733-734` 调用。
- 真正的 SFTP 面板 `SftpBrowse.ets:313-340`（`enqueueDownload/enqueueUpload`）入队时既不绑上下文也不申请后台任务 → 从"传输"Tab / 终端 SFTP 弹层发起的大文件，切后台照样被系统回收。
- 改法：把 `bindXferContext(ctx) + startXferBackground()` 收敛到 `TransferHub.pump()` 取到首个任务处（上下文由页面 `aboutToAppear` 绑定一次），不要散布在调用点。

**P1-7 鸿蒙：入队即显示"下载完成/上传完成"**
- `TerminalPage.ets:2403-2406`、`2481-2484`：入队成功返回 `OK|path|0` 时仍拼接 `✔ ${t('sftp.done')}` / `✔ ${t('sftp.uploadDone')}`，只补了一句"（进度见「传输」页）"，并且还带 `0B`。
- 实际语义是"已排队"，安卓侧同类动作只给队列入口不宣称完成（`SftpBrowseScreen.kt` 无完成文案）→ 双端口径也不一致。
- 改法：新增 `mobile.term.sftp.enqueued`（四语）"已加入传输队列"，完成态交给队列页/通知；完成文案里不要再出现 `0B`。

**P1-8 鸿蒙：handoff 解析抛异常 + 错误码原样直出**
- `handoff.ets:60` `decodeURIComponent(v)` 无 try/catch：粘贴含 `%ZZ` 的串直接 `URIError` 冒出（安卓 `Handoff.kt:49` 用 `runCatching` 兜住）。
- `handoff.ets:96-107 handoffErrorKey()` 返回的 `mobile.handoff.err*` 在 `common/i18n.ets` **一条都没有**（实测 4 国查找 0 命中），且 `HostList.ets:251` 根本没调用它，直接把内部码显示成 `✘ scheme` / `✘ empty`。
- 改法：解码包 try/catch 返回 `'encoding'`；i18n 补 4×5 条 `mobile.handoff.err*`；HostList 改用 `t(handoffErrorKey(r))`。

**P1-9 鸿蒙：扫码接力弹层 + xferSection 全中文（四语硬需求）**
- `HostList.ets:260-261、285、296、645、658、665、673`（"扫码接力/扫码/粘贴解析/✔ 已解析/✘ 主机为空/扫码接力 · fp"）。
- `TerminalPage.ets:3549、3552、3573、3580、3586、3595`（"传输任务/刷新/暂停/继续/取消/暂无任务"）。
- 同文件其余位置均走 `t()/mt()`，属新代码未跟进，直接违反 design §5.4「全量对齐」与 §5.5「按最长语言设计」。
- 改法：全部改词条；`rec.note` 不再写指纹（见 D 项）。

**P1-10 鸿蒙：xferSection 对 Queued 任务点"继续"无任何反应（静默失效）**
- `TerminalPage.ets:3580` 的条件是 `Paused || Queued` 都渲染"继续"，而 `TransferQueue.ets:176-186 resume()` 只处理 `Paused` → Queued 行点击后界面/数据/hilog 全无变化。
- 同处不订阅 `TransferHub.onChanged`（`TransferQueue.ets:278-282` 为**单槽**回调），进度只在手点"刷新"时刷新，任务跑完也不会自动变"已完成"。
- 改法：Queued 行不显示"继续"（或让 `resume()` 同时处理 Queued）；`xferSection` 订阅 `onChanged`，并把单槽回调改成监听列表（否则 `TransferQueuePage.aboutToDisappear` 的 `onChanged = null` 会把另一消费者的回调一起抹掉）。

**P1-11 门禁脚本：lint 崩溃时 fail-open（硬闸失效）**
- `tools/lint-harmony-clickable.py:138` 打印链含 `→`/`‹` 等非 GBK 字符，在 Windows 默认控制台实测直接 `UnicodeEncodeError` 崩溃（复现：`python tools/lint-harmony-clickable.py` → Traceback + EXIT=1，只吐了半份 G2 清单；设 `PYTHONIOENCODING=utf-8` 后才是 `G1=0 / G2=101`）。
- `tools/build-harmony-guarded.ps1:26-33` 仅用正则从输出抠 `G1 硬闸违规 (\d+) 处`；崩溃时匹配不到 → `$g1` 保持 0 → `:62` 判定通过并继续 `hvigorw assembleHap`。**门禁在工具自身出错时放行**。
- 改法：`$lintOut = & python ... ; if ($LASTEXITCODE -ne 0) { 打印输出; exit 1 }`（先看退出码，再解析计数）；lint 开头加 `sys.stdout.reconfigure(encoding='utf-8')`，标记字符改 ASCII（`->`）。

---

## 4. 建议改进项（P2，可延后）

| # | 位置 | 问题 | 建议 |
|---|---|---|---|
| P2-1 | `Handoff.kt:69`、`handoff.ets:80` | `v`（协议版本）解析后只存不校验，未来 v2 语义变化会被按 v1 静默处理 | `if (version != 1) return Bad("version")`，UI 提示"请升级客户端" |
| P2-2 | `Handoff.kt:52-58`、`handoff.ets:63-70` | host 无长度/字符集上限，超长串可撑爆卡片布局 | 限 255 字符、拒绝空白与控制字符 |
| P2-3 | `EasySSHNav.kt:406` | 快捷方式用 `Routes.terminal(hostId)`（session 语义），而本版刚新增 `Routes.terminalHost`（`EasySSHNav.kt:81-82`）并注明语义区分 | 改用 `terminalHost`，让路由语义自洽 |
| P2-4 | `ShortcutE9.kt:32、40、42` | `Class.forName("cn.easyssh.app.MainActivity")` 反射；图标用 `android.R.drawable.ic_menu_manage`；四条 `setRank(0)` 全相同（排序丢失） | 用 `MainActivity::class.java`；换品牌图标资源；`setRank(index)` |
| P2-5 | `NotifyCenter.kt:76` | `build()` 在 `appCtx==null` 时 `throw IllegalStateException`，而 `TransferService.onStartCommand`（`TransferService.kt:25`）直接调用 → 进程重建后服务启动即崩 | `appCtx` 为空时返回最小通知或 `stopSelf()` |
| P2-6 | `NotifyCenter.kt:74-95`、`xfer-notify.ets:89-98` | 通知无 `contentIntent`/`wantAgent`，点击无反应（design §6.4「点开队列页」未实现）；鸿蒙侧也没设 `progress` 进度条 | 安卓加 `PendingIntent` 到 `TRANSFER_QUEUE`；鸿蒙加 `wantAgent` + `progress` |
| P2-7 | `xfer-notify.ets:82、99-105` | `enabled=false` 一次置位终身有效，用户事后在系统设置里允许通知也不会恢复（需杀进程） | 加时间窗重试（如 5 分钟）或 `EntryAbility` 前台时复位 |
| P2-8 | `xfer-notify.ets:39-50` | `fmt()` 对 `n<1024` 返回"1KB"（500B 显示成 1KB），`TransferQueue.fmtBytes`、`TerminalPage.fmtB`、`NotifyCenter.fmt` 三处口径不同 | 抽一份 `common/bytes.ets` + Android `Bytes.kt`，统一 `<1024 → B` |
| P2-9 | `TransferQueue.ets:366-370` | 终态映射把 `Canceled` 归到 `'error'` → 用户主动取消也弹"EasySSH 传输失败" | 增加 `'canceled'` 分支，"已取消"文案 |
| P2-10 | `TransferQueue.ets:305-345` | `speedBps` 注释写"进度回调差分/实时"，实现是 `got*1000/elapsed`（全程平均） | 改为相邻两次回调的差分，或改注释 |
| P2-11 | `TransferQueue.ets:336-341、372-377` | 每个 chunk 都 `notifyXfer`（无节流），快盘上可能触发系统通知频率限制 | 与安卓一致按 ≥300ms/≥1% 节流 |
| P2-12 | `HostEdit.ets:147-154` | `fileIo.readSync(f.fd, buf)` 忽略返回值，短读时缓冲尾部为 0x00（密钥被静默截断）；未判 NUL 二进制 | 用返回值切片；补 Android 同款 NUL 判定 |
| P2-13 | `HostList.ets:600`、`HostEdit.ets:355/506/640`、`TransferQueue.ets:542/582` | 多处把 `EText` 换成裸 `Text`（虽补了 `maxLines`），偏离 design §5.5.4「禁止业务代码裸用 Text」 | 若为绕开渲染缺陷，应在 `EText` 内修（并注明原因） |
| P2-14 | `TerminalPage.ets:313`、`TransferQueue.ets:35`、`Me.ets:41`、`Tools.ets:30`、`SftpBrowse.ets:37` | `mt()` 与各自的 `MOBILE_*_DICT` 五份复制 | 收敛到 `common/i18n.ets`，只保留 `t()/mt()` 一条链 |
| P2-15 | `tools/lint-harmony-clickable.py:65-71` | `ONCLICK` 只从下一行起找 → 单行 `Text('x').onClick(...)` **漏报**；包 `Row` 后不校验触控目标 ≥44vp | 同行也要匹配；新增行容器宽高检查（design §5.3） |
| P2-16 | `tools/lint-harmony-clickable.py:20` | 文档写了 `--strict`，实现没读该参数（no-op） | 实现或删掉文档 |
| P2-17 | `tools/gen-pseudo-locale.mjs:11-12、118-122` | 文档说 `--check` 校验"产物与源 key 一一对应"，实现只统计源侧 key 数；且 `values-en-rXA/strings.xml` 仍是 312 key（values 已 354）→ 本版新增 42 条无伪语言覆盖 | `--check` 真做差集并返回非 0；发布前强制重生成 |
| P2-18 | `FeedbackScreen.kt:215-248` | "附日志"开关不附任何日志，只把占位文案拼进复制文本，用户会以为带了日志 | 开关置灰 + 直接提示"日志导出待接入"，不要造假数据进剪贴板 |
| P2-19 | `FeedbackScreen.kt:288` | 末尾按钮位于可滚动 `SubPageScaffold` 内容，滚到底贴手势区（`lint-android-bottom-insets.py` 实测列 G2） | 末尾补 `navigationBarsPadding()` |
| P2-20 | `DataStoreSettings.kt:45` | 新键 `"hostList.pullToRefresh"` 用 camelCase，与全仓 snake_case 键（`lock_timeout_min` 等）不一致 | 统一 `host_list_pull_to_refresh` |
| P2-21 | `HostEditScreen.kt:232-345`（保存 `:285`、保存并连接 `:341`） | "保存"（outlined）已不再回调 `onSave(h,false)`，`EasySSHNav.kt:209-211` 的 `popBackStack()` 分支成为死代码；同时页内"保存"与底部"保存并连接"两套入口语义重叠 | 明确"保存=留在本页"，删死分支或在注释写明 |
| P2-22 | `TerminalPage.ets:3603` | `.visibility(this.xferTick >= 0 ? Visibility.Visible : Visibility.Visible)` 恒真、无作用 | 删除（或改为真正需要的刷新触发） |
| P2-23 | `TerminalPage.ets:2118-2124` | "复制全部输出"仍 fire-and-forget（`runPageJs`），hook 缺失时静默无反应，与同文件对"清屏"的 F-33 处理不一致 | 同改 `runPageJsResult` + 失败提示 |
| P2-24 | 仓库根 | `hs_err_pid14368.log`（22:06:56 JVM 崩溃残留）、`android/gradle-*.log` 20+ 个、`build-rust-core.log` 等未跟踪垃圾污染 `git status` | 清理并补 `.gitignore`（`*-build.log`、`gradle-*.log`、`hs_err_pid*.log`） |
| P2-25 | `tools/build-harmony-guarded.ps1:73-76` | 未按 AGENTS.md:114 检查是否有其它 `hvigorw/gradlew` 在跑就开构建；`DEVECO_SDK_HOME` 硬编码机器路径 | 构建前 `Get-Process java,node` 检查 + 环境变量缺省回落 |

---

## 5. 未覆盖 / 无法判断项

1. **真机行为**：通知是否真到达、前台服务在切后台后是否存活、ScanKit 回调时序、顶部 6 个图标（`← ▾ 📢 ⌕ 📁 ⌘ ⋮`，`TerminalPage.ets:2991-3060`）在 en/ko + 360dp 小屏是否挤压——均需真机/模拟器；本次按指示未占用通道、未截图。
2. **Android 13/14 运行时**：P1-1 的后果（通知被拒 / `SecurityException`）依赖系统版本，本机无对应设备，只能按平台规则静态判定。
3. **传输数据面真实性**：`sftpDownloadResumable/sftpUploadResumable` 的进度 TSFN（`"p:<已传>:<总>"`，512KB 一条）与 `.part` seek 续传只从 `easyssh-napi.d.ts:55-70` 与 `crates/easyssh-ohos/src/lib.rs:660-740` 确认接口与注释口径，未实测 100MB 续传。
4. **编译验证**：按要求跳过构建；仅有既有产物与日志佐证——`android/gradle-539.log` 末尾 `BUILD SUCCESSFUL in 3m 40s`（仅 `Icons.Filled.List` 弃用告警），`app-debug.apk` 438,292,341B @12-12 01:14:01，`entry-default-signed.hap` 10,692,776B @12-12 01:17:35，均晚于其源码最后改动时间（符合 AGENTS.md:105）。
5. **未逐行读的大改文件**：`MeScreen.kt(+404)`、`ToolsScreen.kt(+56/-)`、`Me.ets(+635)`、`PersistentStores.kt(+642)`、`SshBridge.kt(+113)`、`crates/*/src/lib.rs`——超出本次划定的重点清单，仅做了交叉引用（如 `NotifyCenter` 调用点、`TransferHub` 调用点）。
6. **视觉/品牌核对**（Emerald 分档主色、圆角、触控尺寸）未做像素级比对，只核对了代码里的 token 引用是否走 `AppTheme/Dimens`。

---

## 6. 评审方法说明（实际读取清单）

**基准规范（3 份）**
- `AGENTS.md`（全 137 行，含 F-26/27/28/29/31/32/33/34、并发构建、点击可点性、输入后重新取点、产物时间等硬规则）
- `docs/mobile-ui-design.md`（全 432 行，§5.4 四语、§5.5 布局适配与工程机制、§6.4 传输、§7 E5/E6/E9）
- 改动清单：`git status --porcelain`（217 项未跟踪）、`git diff --stat`（56 文件 +6356/−493）、`git log --oneline`（顶点 `781bca9 v5.3.2`）、`git diff --cached --stat`；以及按 mtime 排序的源码列表（`EasySSHNav.kt` 01:09:25 最新）

**逐文件实读（本版新增/修改）**
- 安卓新增：`bridge/Handoff.kt`(81)、`notify/NotifyCenter.kt`(197)、`notify/TransferService.kt`(34)、`ui/ShortcutE9.kt`(65)、`ui/pages/FeedbackScreen.kt`(307)
- 安卓改动：`ui/EasySSHNav.kt`(465 + 全量 diff)、`ui/pages/HostListScreen.kt`(diff 全文)、`ui/pages/HostEditScreen.kt`(diff 全文)、`MainActivity.kt`(101)、`AndroidManifest.xml`(diff + 权限段)、`build.gradle.kts`(diff)、`ui/DataStoreSettings.kt`(diff)、`ui/EasySSHModels.kt`(diff)、`bridge/TerminalWebBridge.kt`(diff)、`ui/pages/SftpBrowseScreen.kt`(diff)
- 鸿蒙新增：`common/handoff.ets`(107)、`common/xfer-notify.ets`(172)
- 鸿蒙改动：`pages/TerminalPage.ets`(695 行 diff 全文 + 相关原文段 305-322、3544-3600)、`pages/TransferQueue.ets`(diff 全文 + 258-302/410-449)、`pages/HostList.ets`(diff 前 190 行 + 238-303/630-700 原文)、`pages/HostEdit.ets`(diff 全文)、`entryability/EntryAbility.ets`(diff)、`module.json5`(diff)、`AppScope/app.json5`(diff)、`resources/base/element/string.json`(diff)、`rawfile/nterm/index.html`(diff)、`common/EText.ets`(diff)、`pages/Index.ets`(diff)、`pages/terminal/QuickChips.ets`(diff)、`easyssh-napi.d.ts`(diff)
- 工具/门禁：`tools/lint-harmony-clickable.py`(153 全文 + 实跑)、`tools/lint-android-bottom-insets.py`(1-120 + 实跑)、`tools/build-harmony-guarded.ps1`(85 全文)、`tools/gen-pseudo-locale.mjs`(142 全文)
- 数据/资源核对：`res/values*/strings.xml`（4 语 354 键逐键名比对、新键译文抽检）、`common/i18n.ets`（530 个被引用键 × 4 段存在性扫描、`mobile.handoff.*` 0 命中、`MOBILE_TERM_DICT` 结构）、`crates/easyssh-ohos/src/lib.rs`（resumable/cancel 相关行）、`bridge/PersistentStores.kt`（NotifyCenter 调用点 931-1017 段）

**实跑命令（真实输出已引用）**
- `python tools/lint-harmony-clickable.py` → 崩溃（GBK）；`PYTHONIOENCODING=utf-8` 下 → `G1 硬闸违规 0 处 / G2 风险清单 101 处`
- `python tools/lint-android-bottom-insets.py` → `扫描 14 文件 / 23 页根 / 7 处底部入口`、`G1 0 处`、`G2 2 处`（`FeedbackScreen.kt:288`、`MeScreen.kt:716`）
- `android/gradle-539.log` 尾 25 行 → `BUILD SUCCESSFUL in 3m 40s`；产物 `app-debug.apk` / `entry-default-signed.hap` 的 Length+LastWriteTime 与源码 mtime 对比

**明确未读（禁读材料，按指令回避）**
`coord/inbox/EasySSH.md`、`docs/mobile-regression-result.md`、`docs/mobile-acceptance-summary-*.md`、`docs/release-notes-v5.3.9.md`、任何 `*交付回报*` 文本、`docs/mobile-spec-compliance-audit.md` / `docs/mobile-harmony-closeout.md` / `docs/clickable-risk-inventory.md` / `docs/android-inset-risk-inventory.md` 等结论型文档（后两者只作为门禁脚本的输出目标被提及，未读取其内容作为判据）。
