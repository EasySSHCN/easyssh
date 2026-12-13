# EasySSH 手机版第 2 棒回归结果（CH-A · 2026-12-10 09:30–11:42）

> 监管窗口：lead 批准排程第 2 棒，CH-A 已按第五节单通道先释放；CH-B 自 10:15 失联（端口变化，待 lead 确认新端口）。

## 一、已验证通过（真机截图归档 docs/it-r*.png）

| # | 项目 | 证据 |
|---|---|---|
| 1 | **终端真连接（四层根因修复）** | `it-r5-connected.png`：sshConnect OK 125ms → s:open → `[connected]` + banner + prompt；视口 44×30 多行正常（fit 塌陷修复） |
| 2 | 上行通道 | `it-r6-echo.png`：whoami 回显完整（channel.data 直写修复） |
| 3 | 快捷命令 11 条种子 | `it-r5/r8`：chips 横滚（系统信息/磁盘占用/内存使用/负载…），点击注入 `df -h` 执行 |
| 4 | 启动锁全链路（B2 修复） | `it-rg-pin.png`（PIN 设置对话框）→ `it-rm-lockscreen.png`（冷启锁屏：品牌绿锁+PIN 键盘）→ `it-ro-unlocked.png`（PIN 123456 解锁进主页） |
| 5 | WebDAV 推送 | `it-rq/rr`：确认框→已推送 2159 字节→davroot 落盘 `easyssh-backup.esshbak`（MAGIC=ESSHBAK1） |
| 6 | WebDAV 拉取/合并 | `it-ru-pulled.png`：已合并 新增主机 0 · known_hosts 1 · 快捷命令 0 · 宏 0（保守合并语义正确） |
| 7 | 包安全审计 | 六敏感字段（test123/123456/backup123/anonymous/主机IP/主机名）零明文 |
| 8 | known_hosts 首连采集 | `it-s1-reconnect.png`（安全页）：127.0.0.1:2222 指纹 SHA256 落库 + 移除操作 |
| 9 | 密钥生成 UI | 同上：ed25519/RSA + 私钥口令 + 生成密钥对 |
| 10 | 浅色主题错档主色 | `it-rw-light.png`：浅色底 + 分组标题 #059669 深档 |
| 11 | 品牌图标 | `it-rl-lockon.png` 桌面：深色圆角底+蓝色闪电（与 Windows icon.png 同源） |
| 12 | HostStore 状态回写 | `it-ro-unlocked.png` 卡片绿点（连接态）；主机去重（lab-2222 仅一条） |

## 二、未闭环项（转下一批修复）

| # | 发现 | 严重度 | 说明/建议 |
|---|---|---|---|
| F-01 | SFTP 远程列表空/刷新无响应 | major | 代码链路审读通过（Rust uniffi async_runtime 五操作全标注 ✅、RustSftpBridge.listRemote 日志/流 key 正确 ✅、SftpBrowseScreen auto-list 与刷新接线正确 ✅）——高度怀疑 paramiko SFTP server 与 russh-sftp 客户端兼容（server listdir_attr 空返回），**待下一窗口换真实 sshd 或换测试 server 复验** |
| F-02 | 语言行点击无响应 | **已降级：代码链路审读全通**（MeScreen onClick→onOpen("language") ✅、Nav 路由 composable ✅、navigate 分发 ✅）——疑为冒烟操作时序/坐标问题，待真机复验 |
| F-03 | 断线重连 H3 自动路径未真机验证 | major | 杀 server 后未及验证黄条倒计时→重连绿字（代码在 TerminalWebBridge），待下一窗口 |
| F-04 | 四语即时切换受平台限制 | minor(平台) | Mate40Pro=API31，AppCompatDelegate 应用级 locale 需 API33+；鸿蒙端不受限，待 CH-B 恢复补验 |
| F-05 | ad-int 半成品 | **已闭环（主线亲修）**：build-rust.ps1 重出三 ABI so（arm64 3.30MB/v7a 2.43MB/x86_64 3.88MB，含 10:20 取证日志）+ gradlew assembleDebug BUILD SUCCESSFUL |
| F-06 | 鸿蒙语言页"简体中文"选项文字缺失（仅绿点） | major | it-hb10 取证；对照：繁體/English/한국어 均正常显示——首行文本渲染异常（疑颜色=背景或 EText 条件渲染分支） |
| F-07 | 鸿蒙语言页标题错显"我的"（应为"语言"） | minor | it-hb10 |
| F-08 | 鸿蒙语言页/外观页提示条棕底异常（应中性/绿系） | minor | it-hb10/13：提示条背景疑似误用 warning 深色变体 |

## 三、CH-B（鸿蒙侧）未执行项

品牌图标桌面显示、浅色主题、四语即时切换、WebDAV 推送、终端真连接、chips 旧种子自动迁移、终端页交互——**全部待 CH-B 端口恢复后补验**（建议 lead 确认新端口后开专项窗口）。

## 四、环境与善后

- dev SSH server（2222）与 WebDAV（8899）保留运行，供下一窗口/CH-B 复用
- CH-A 设备：EasySSH 保留（暗色+启动锁开启状态，测试后建议 YG 决定是否 `pm clear`）；EasyRDP 已 force-stop（其 10:30 释放行确认第 1 棒结束）
- 台账：CH-A 释放行已追加；CH-B 失联声明已追加（待 lead 处置）

## 五、v5.3.2 桌面端冒烟（2026-12-10 14:06，零通道监管）

`dist/EasySSH-5.3.2-portable.exe` 启动正常：标题栏 EasySSH v5.3.2、侧栏/工具栏/新建连接表单全要素、**快捷指令行 11 条完整**（系统信息/磁盘占用/内存使用/负载运行时长/监听端口/耗资源进程/最近登录/网络连通/重启 sshd/清屏/TOP）、底部状态"就绪"。smoke-gate 门禁已过（FileVersion=5.3.2 + 启动冒烟 8s）。

## 六、v5.3.2 发布物料清单（2026-12-10 11:54–11:56）

| 产物 | 路径/大小 |
|---|---|
| Windows portable | dist/EasySSH-5.3.2-portable.exe（18.6MB，SHA256 b808d50…） |
| win32-x64-portable.zip | 6.4MB（SHA256 cb42882…） |
| update.exe / gateway-deploy.zip | 18.6MB / 3.6MB（gateway SHA256 13ade82…） |
| source.zip | 79MB |
| 鸿蒙 HAP | harmony/entry/build/default/outputs/default/entry-default-signed.hap（10.1MB，versionName 5.3.2 / versionCode 5030200） |
| 安卓 APK | android/app/build/outputs/apk/{debug 24.1MB / release 20.1MB}（versionName 5.3.2 / versionCode 5030200） |

渠道拍板（YG 2026-12-10 14:00）：**安卓自建 OTA；鸿蒙自建 OTA 先兼容（应用市场暂缓，手续后补）**。OTA 实现：ad-ota（安卓）/ hm-ota（鸿蒙）进行中，manifest 格式统一 {version,versionCode,url,sha256,notes,releaseDate,signature}（Ed25519）。


## 七、v5.3.3 内测修复版（2026-12-10 17:05–17:33，CH-A）

| 项 | 结果 |
|---|---|
| F-01 SFTP 远程列表 | **闭环**：根因=paramiko 测试 server SFTPServer 缺陷（Garbage packet，paramiko 客户端亦复现）；换 asyncssh server 后 sftpLs ok entries=2（big.bin 512KB/welcome.txt 47B + 下载按钮渲染） |
| F-03 断线重连 | **客户端机制全验**：◐1/5 徽章、黄条「1 秒后第 1/5 次重连」、取消按钮、s:open RECONNECTED 事件全部真机呈现；重连持久性受 asyncssh shell 生命周期限制（测试设施），待真实 sshd 终验 |
| 新挖产品 bug（已修） | connectJob 完成后未复位 → 同会话重入终端永不重连；修复为 isCompleted 判定，真机验证「首次失败后重入可重新连接」 |
| 干净安装全链路 | PASS：终端 214ms 连接 + banner/prompt、11 条 chips、known_hosts 首连采集、SFTP 列表、语言页 3 处 UI 修复后渲染正常 |
| v5.3.3 发布 | 双端 OTA 已更新：https://easyssh.cn/ota/{harmony,android}/（manifest 5.3.3 / 5030300 在线）；HAP 10.34MB / APK release 20.3MB |
| 收尾 | CH-A 三步规范执行（force-stop+HOME+pm clear+APP 保留干净），台账释放行已登记 |


## 八、EText 响应性缺陷与批量修复（2026-12-10 18:45–18:56）

**根因（F-06/F-07 及系统级隐患）**：harmony/entry/src/main/ets/common/EText.ets 的全部属性
（content/text/lines/color/fsize/weight/falign/fullWidth/tabular）都是**普通成员变量**，
没有 @Prop/@Link 装饰 —— ArkTS 父组件重建时不会把新值同步给子组件的普通成员，
导致**依赖本页 @State 的动态文本在首次渲染后不再更新**：
- F-07：我的 页子面板标题永远显示「我的」（panel 切换后标题不变）
- F-06：语言页 ForEach 首项文字缺失

**@Prop 方案失败**：给 EText 全部属性加 @Prop 后编译通过，但真机启动即 **AAFWK-JS_ERROR 崩溃**
（faultlog 18:45:27，进程消失），已回滚。疑与组件内 
esolvedContent() 读 @Prop、枚举类型 @Prop
或 @Builder 上下文传 @Prop 的组合限制有关，需官方规范核对后另行验证。

**采用方案**：动态文本改用**原生 Text 表达式绑定**（ArkUI 内置组件，参数为表达式，随状态刷新），
并保留 §5.5 的 maxLines/ellipsis 约束（Text(expr).fontSize().fontColor().maxLines().textOverflow()）。
- 转换脚本：	ools/convert-dynamic-etext.py（括号配对解析，只改 content 含 	his. 的 EText）
- 覆盖：**39 处**（Me 12 / SftpBrowse 9 / Tools 9 / TransferQueue 2 / Lock 2 / HostList 3 / HostEdit 2）
- 剩余动态 EText：**0**（全量扫描确认）
- 编译：hvigor BUILD SUCCESSFUL（HAP 10,307,871B @ 18:56）
- 备份：docs/backup-etext/（改造前 7 个页面原件）
- 待真机验证：标题/语言行/toast/传输状态/OTA 字段等是否随状态刷新


## 九、v5.3.4 发布（2026-12-10 19:05–19:08，鸿蒙 OTA）

| 项 | 结果 |
|---|---|
| F-06 语言首行文字 | **修复 ✅**（真机截图 it-w3-span：首行「简体中文 ●」绿字+绿点同行）。终版方案=Text+Span 单节点富文本：Row 内 Text 与条件渲染兄弟节点共存时 layoutWeight 分配异常致塌陷（width('100%') 亦无效），Span 消除布局竞争 |
| F-07 子面板标题 | **修复 ✅**（真机 it-w5：语言页标题「语言」、外观页「外觀（主題/外觀主題/字號）」随面板刷新） |
| F-08 提示条 | **修复 ✅**（中性底色，棕底消除） |
| 系统级隐患 | 39 处动态文本（Me 12/SftpBrowse 9/Tools 9/TransferQueue 2/Lock 2/HostList 3/HostEdit 2）全部改原生 Text，剩余动态 EText **0** |
| 冒烟/收尾 | 回列表正常无崩溃；CH-B 三步收尾（force-stop+bm clean -c/-d+HOME，APP 保留） |
| 发布 | 鸿蒙 OTA **v5.3.4 / 5030400** 在线（https://easyssh.cn/ota/harmony/，sha256 9638bf09…，HAP 10,308,331B）；安卓保持 v5.3.3（Compose 无此问题） |
| 工具 | tools/convert-dynamic-etext.py（括号配对解析转换器）；备份 docs/backup-etext/ |

---

## 十、v5.3.5 修复批真机验收（CH-A · 2026-12-11 13:14–13:58，提前释放）

> 产物：`app-debug.apk` 438,205,726B（versionName 5.3.5 / versionCode 5030500，13:20 构建，含 C-01/C-02/C-03 修复）
> 通道：CH-A 192.168.200.161:5555（lead 13:13 实测空闲后批准，窗口 13:14–14:14）
> 网络方案：`adb reverse tcp:2222/8899` → 手机连 `127.0.0.1`，**全程未连 192.168.200.25**（红线合规）

### 一、通过项（截图归档 `docs/it-v535/`）

| # | 项 | 证据 |
|---|---|---|
| 1 | **C-01 下载 100MB + 真实进度** | `step-12-p1.png` 队列 1 / 1.5MB/s / 3% → 8%（旧版为 35% 占位，已换成真实 TSFN 百分比） |
| 2 | **C-01 断点续传实证** | 首次在 ~19MB 处中断后重传：日志 `sftp: download /big100.bin bytes=84475904 resume_from=20381696`，`DOWNLOAD ok total=104857600 resumedFrom=20381696` |
| 3 | **C-01 完整性** | 手机 `files/big100.bin` 104,857,600B，`sha256sum` = `20492a4d…09e0e` 与 PC 源文件**完全相同**；`.part` 已原子改名消失 |
| 4 | **C-02 主密码设置** | SecurityScreen「主密码（与桌面同源）」区块；设置后状态「已设置」+ toast「主密码已设置」，切到修改/立即锁定态（`step-16-mpw-set.png`） |
| 5 | **C-02 PIN 冷启解锁（wrap 路径）** | 设 6 位 PIN → 冷启出现锁屏 → 输 PIN 解锁进主机列表（`step-18-lockscreen.png` / `step-19-unlocked.png`）；证明 `lock.pin.wrap` → `masterpwUnlockWith` 解出同一 DEK |
| 6 | **C-03 冲突弹层（mtime+设备名）** | 推送 2223B 后本地改名（mtime 13:39）→ 拉取弹「同步冲突（1 项）」：`lab-sftp-v2 / 127.0.0.1:2222:test`、**本机 12-11 13:39** vs **Android · 12-11 13:23**（`step-21-conflict.png`） |
| 7 | **C-03 裁决与回执** | 选「保留本机」→ 回执「已合并：新增主机 0 · 更新 0 · 冲突 1 · known_hosts 1 · 快捷命令 0 · 宏 0」，主机名保持 `lab-sftp-v2`（`step-22-conflict-resolved.png`） |
| 8 | **C-04 相关文案** | 同步页新提示「冲突按 mtime + 设备名提示合并」正常渲染 |
| 9 | 回归：终端连接 / 断线重连 | 连接 banner+prompt 正常；传输期间连接掉线时出现「channel closed · 1 秒后第 1/5 次重连」◐1/5 黄条（重连机制在工作） |
| 10 | 回归：chips 前 5 条 | 终端页 chips 行只显示 5 条以内 + 行尾 ▸（`it-v535` 终端截图） |

### 二、新发现缺陷（转下一批）

| # | 缺陷 | 严重度 | 复现与证据 |
|---|---|---|---|
| **F-09** | **导航到「传输队列」页即中断在途传输**（任务变「失败」，进度停在 ~10–21MB） | **P0（阻塞暂停/续传 UI 验证）** | A/B 隔离：不导航 12s 稳定 18%；打开队列页 6s 后即「失败 21.0MB」。3/3 复现（19MB/10MB/21MB）。日志：`sftp: opening sftp channel` 后无任何后续，Kotlin 侧无异常栈。疑因：SFTP 页离开组合后列表/会话资源释放与在途通道冲突，或进度回调线程写 StateFlow 触发重入。**暂停按钮只在队列页，故 C-01 的「暂停→继续」本轮无法验证**（续传已验证：重跑任务从 .part 续） |
| **F-13** | **本地 app-files 面板列不出刚写入的文件**（`run-as` 可见 `upload-test-60m.bin` 62,914,560B，UI 显示「空目录」，点刷新无效） | major（阻塞上传路径验证） | `ui-82/ui-83` + `run-as ls -l files` 对照。怀疑 `resolveLocalDir` 对 `/app-files` 合成路径的解析落到不存在的字面路径 |
| F-14 | 拉取确认框文案仍是旧语义「（已有同配置不覆盖）」，与实际的 mtime 合并+冲突裁决不一致 | minor（文案） | `ui-67` 截图 |
| F-15 | 传输页/SFTP 路由下底部 Tab 栏被覆盖，需 BACK 才能回 Tab | minor（可达性） | `step-14-tabs.png`（传输页无 Tab） |

### 三、本轮未执行（窗口内时间不足，转下一窗口）

1. **上传 100MB + 暂停→继续**（被 F-13 阻塞）。
2. **生物识别解锁**（需人工指纹；本轮只验了 PIN wrap 路径）。
3. **改主密码（旧→新）** 与**立即锁定**（UI 已见入口，未点验）。
4. **旧 PIN 摘要透明迁移**（需先装旧版本再升级，未编排）。
5. **四语系统语言回退**（C-04 改的是「非四语→zh-CN」；真机改系统语言需 root/设置页，未执行；仅代码+编译验证）。
6. **known_hosts 首连弹出、密钥生成、网关页**回归（上一轮已过，本轮改动不涉及）。

### 四、收尾

- 三步已执行：`am force-stop` + `KEYCODE_HOME`（前台=华为桌面）→ `pm clear cn.easyssh.app`（Success）→ **APP 保留未卸载，versionName=5.3.5**
- `adb reverse --remove-all` 已清；PC 侧 2222/8899 测试服已停；100MB/60MB 测试文件已清理
- 说明：设备上现只有 5.3.5（debug 版）一个包，**不存在独立的正式包**，故未执行 lead 批复里的「卸载 debug 包保留正式包」——按 LB 永久规定「保留干净 APP 不卸载」处理，已在此登记

---

## 十一、F-09 / F-13 / F-14 修复记录（2026-12-11 13:45–13:55，代码就绪待复验）

| # | 根因（真机复现定位） | 修复 | 落点 |
|---|---|---|---|
| **F-09** | 首次下载/上传在 **调用方协程**（SFTP 页 `rememberCoroutineScope`）里直接 `executeTransfer(...)`；导航到「传输队列」页 → 该作用域被取消 → `withContext(IO)` 抛 CancellationException → 任务判失败（不导航 12s 稳 18%，打开队列页 6s 即失败于 21MB，3/3） | 新增 `ResumableTransferStore.startInBackground(spec, resume)`：首次传输也走 store 自带 `SupervisorJob + Dispatchers.IO`，与页面生命周期解耦；并加 `runGate`（`Mutex`）保证同一 SSH 连接**串行**跑，不并发开多条 SFTP 通道 | `PersistentStores.kt`：`download()`/`upload()` 改为入队后 `startInBackground`；`launch()` 内 `runGate.withLock { run(...) }` |
| **F-13** | 根条目展示名是 `app-files (/data/user/0/<pkg>/files)`，点击回传**整串**；`resolveLocalDir` 原样返回 → `File("app-files (…)")` 不存在 → 面板永远「空目录」 | `resolveLocalDir` 正则剥离 `label (path)` 展示壳，取括号内真实路径（三根条目通用） | `PersistentStores.kt::resolveLocalDir` |
| **F-14** | 拉取确认框文案仍是旧语义「已有同配置不覆盖」，与实际 mtime 合并 + 冲突裁决不一致 | 四语文案改为「按修改时间比对，更新覆盖、冲突逐项裁决」（en/ko/zh-TW 同步） | `res/values*/strings.xml`：`me_sync_pull_confirm` |

**产物**：`app-debug.apk` 438,356,726B / **versionName 5.3.6 / versionCode 5030600**（13:54 构建，BUILD SUCCESSFUL；四语 parity ALL GREEN）。

**复验要点（下一窗口，约 15 分钟）**
1. 下载 100MB → 中途切到「传输队列」页 → 进度**继续**（F-09 核心断言）；
2. 队列页点「暂停」→ 状态已暂停、`.part` 保留 → 「继续」→ 从断点续传到 100% → 哈希一致；
3. 本地面板进 `app-files` → **能看到文件**（非空目录）→ 长按上传 60MB → 远端大小一致；
4. 拉取确认框显示新文案（F-14）。

---

## 十二、v5.3.6 修复复验结果（CH-A · 2026-12-11 14:03–14:18）

> 产物：`app-debug.apk` 438,356,726B / **versionName 5.3.6 / versionCode 5030600**
> 窗口 14:03–14:23（提前 5 分钟释放）；走 `adb reverse tcp:2222/8899`，手机连 `127.0.0.1`，未连 .25

| # | 断言 | 结果 | 证据 |
|---|---|---|---|
| 1 | **F-09**：下载中切到「传输队列」页，传输不被中断 | **PASS ✅** | 未导航时 10%（1.3MB/s）→ 切页 6 秒后 **22.0MB / 100.0MB · 1.4MB/s·传输中**（旧版同动作必「失败」）`step-01-nav-queue.png` |
| 2 | 暂停 → `.part` 保留 | **PASS ✅** | 「已暂停 37.5MB/100MB」；`files/big100.bin.part` = 39,387,136B `step-02-paused.png` |
| 3 | 恢复 → 断点续传 → 完成 | **PASS ✅（含 UI 缺陷见 F-16）** | `.part` 从 39MB 涨到 74MB → 最终 `big100.bin` 104,857,600B、「已完成 100%」 |
| 4 | 完整性 | **PASS ✅** | `sha256sum` = `20492a4d0d84f8beb1767f6616229f85d44c2827b64bdbfb260ee12fa1109e0e`，与 PC 源**逐字节一致** |
| 5 | **F-13**：本地面板列出 app-files 内文件 | **PASS ✅** | `/app-files (/data/user/0/cn.easyssh.app/files)` 下列出 `big100.bin 100.0MB`、`profileInstalled 24B`（旧版恒「空目录」）`step-05-local-list.png` |
| 6 | F-14 拉取确认框新文案 | 未真机验（代码 + 四语 parity ALL GREEN） | — |

### 新发现缺陷（本轮复验副产物）

| # | 现象 | 严重度 | 证据/线索 |
|---|---|---|---|
| **F-16** | 恢复后任务卡仍显示「排队中 · 37.5MB · 0B/s」，直到完成才跳「已完成 100%」；实际磁盘字节在涨（39MB→74MB） | major（体验，不影响数据正确性） | 推测 `ResumableTransferStore.onProgress` 在 state=QUEUED 时不更新/不回填 RUNNING；`resume()` 置 QUEUED 后未在首个进度回调切回 RUNNING |
| **F-17** | 本地面板长按文件点「上传到远程」→ **队列无任务、远端无文件、无错误提示**（静默失败） | **major（上传路径仍不通）** | 连点「↑」按钮与长按菜单两种入口均无效果；`it-v536/ui-13~15.xml` 队列恒 0；远端 `tools/ftproot` 无新文件 |

### 收尾

`am force-stop` + `HOME`（前台=华为桌面）→ `pm clear`（Success）→ **APP 保留，versionName=5.3.6**；`adb reverse --remove-all`；PC 测试服已停；60MB 测试源已删。
说明：设备上仍只有 debug 一个包（无独立正式包），按「保留干净 APP 不卸载」处理，未执行「卸 debug 留正式」。

---

## 十三、CH-B 鸿蒙侧同批验收（2026-12-11 14:21–14:46，提前释放）

> 产物：`entry-default-signed.hap` 10,547,185B（versionName 5.3.4/5.3.5 按 HAP 清单；鸿蒙 `bm dump` 的 versionName 实测为空/0，属已知现象）
> 通道：CH-B `192.168.200.218:40479`；`hdc rport tcp:22222/8899` 反打，手机连 `127.0.0.1`，未连 .25

| 项 | 结果 |
|---|---|
| 装机 | **PASS** `install bundle successfully` |
| hdc rport | **PASS**（22222/8899 建立；收尾 `fport rm` 已清空，`fport ls = [Empty]`） |
| 建站 + 连接 | **PASS**：终端页 ● 状态 + 「已连接 · pty/shell 已建立」（截图 `docs/it-v535b/harmony-connected-evidence.jpeg`），证明鸿蒙侧反向通道 + 口令认证 + pty/shell 全链可用 |
| C-01 下载 100MB + 暂停→继续 | **未完成**（UI 自动化阻塞，见下） |
| C-02 主密码 + PIN 冷启 | **未完成** |
| C-03 WebDAV 冲突弹层 | **未完成** |

### 本轮阻塞点（工具/流程，不是产品缺陷）

1. 鸿蒙 `uitest uiInput inputText` **只能追加、没有清空**；表单默认值（端口 `22`、用户名 `root`）无法重置，反复出现 `2222222` / `roottesttesttest`，纠正耗时把窗口吃光。
2. 「底部 传输 Tab」与「终端 ⋮ → SFTP 文件」两处入口在 `uitest uiInput click` 后均未跳转（终端页全屏覆盖 Tab；菜单项点击后仍停留终端），需人工点。

### 下轮方案（已确认可行）

鸿蒙 `TerminalPage` 支持启动参数直连（源码 header 已注明）：

```powershell
hdc shell "aa start -a EntryAbility -b cn.easyssh.app --ps term 1 \
  --ps termHost 127.0.0.1 --ps termPort 22222 --ps termUser test --ps termPass test123 --ps termAuth password"
```

可**完全绕过建站 UI**，直接从终端态开始测：传输 Tab 的 SFTP 入口只需在终端页内点「⋮ → SFTP 文件」或先 BACK 回列表再点 Tab。建议下轮 25 分钟窗口，按 C-01（下载+暂停/继续）→ C-02（我的→安全，鸿蒙 `inputText` 用「先长按选全再删」或直接输入不含默认值的字段）→ C-03 顺序执行。

### 收尾
`aa force-stop` → `bm clean -n cn.easyssh.app -c` 与 `-d`（均 success）→ `ps -ef | grep easyssh` 无残留 → **APP 保留未卸载**；`hdc fport rm` 三个 reverse 清理完毕；PC 侧 asyncssh 测试服已停。

---

## 十四、F-16 / F-17 修复记录（2026-12-11 14:52–15:01，v5.3.7 待复验）

| # | 根因 | 修复 | 落点 |
|---|---|---|---|
| **F-16**（恢复后进度不刷新） | `ResumableTransferStore.onProgress` 首行 `if (task.state != RUNNING) return`；而 `resume()` 先把任务置 `QUEUED`，于是**全部进度回调被丢弃** —— 磁盘字节在涨、界面却停在「排队中 · 37.5MB · 0B/s」，直到完成瞬间才跳 100% | 改为「终态（DONE/FAILED/CANCELED/PAUSED）才忽略」，其余状态一律接管，并在首条进度把 `QUEUED → RUNNING`；速度差分基线与状态推进都基于新基准 | `PersistentStores.kt::onProgress` |
| **F-17**（上传静默失败） | 与 F-13 同源：本地面板回传的是**展示名路径** `/app-files (/data/user/0/<pkg>/files)/u60.bin`，旧 `upload()` 原样传给 Rust → `std::fs::metadata` 必失败；且因为传输已转后台，异常不再回到 UI → **无队列任务、无报错** | `upload()` 先按 `label (path)` 规则归一化父目录（复用 `joinLocal` → `resolveLocalDir`）再拼文件名；并加 `upload enqueue name=… src=… remote=…` 日志便于复验取证 | `PersistentStores.kt::upload` |

**产物**：`app-debug.apk` 438,205,850B / **versionName 5.3.7 / versionCode 5030700**，BUILD SUCCESSFUL（15:01）。

**复验要点（下一窗口）**
1. 恢复后任务卡应**立刻转「传输中」并实时刷新百分比/速度**（F-16）；
2. 本地面板长按文件 →「上传到远程」→ 队列出现任务、进度推进、远端出现同名文件且大小一致（F-17）；
3. 回归：下载/暂停/继续/切队列页不中断（F-09 已验，防回归）。

---

## 十五、v5.3.7 复验结果（CH-A · 2026-12-11 15:06–15:16，提前释放）

> 产物：`app-debug.apk` 438,205,850B / **versionName 5.3.7 / versionCode 5030700** / SHA256 `51B4EAA12699D3EE8C47D7DE324D2A5A1BEE3F50A1F79FB9A77AEA16BB62DC68`
> 装机实证：`dumpsys package` → versionCode=5030700 / versionName=5.3.7

| # | 断言 | 结果 | 证据 |
|---|---|---|---|
| 1 | **F-16**：恢复后进度实时刷新 | **PASS ✅** | 24.0MB 暂停 → 点「恢复」→ **3 秒内变「传输中 30.4MB / 100.0MB · 1.5MB/s」**并持续（旧版卡在「排队中 24.0MB·0B/s」直到完成）`step-01-resume.png` |
| 2 | **F-17**：上传不再静默 | **PASS ✅** | 日志 `upload enqueue name=u8.bin src=/data/user/0/cn.easyssh.app/files/u8.bin remote=/u8.bin`（展示名已归一化）→ `sftp: upload … bytes=8388608 resume_from=0` → `UPLOAD ok`；远端 `tools/ftproot/u8.bin` = **8,388,608B 与源一致**；队列页有任务与完成态 `step-02-upload-ok.png` |
| 3 | F-09 回归（切队列页不断流） | **PASS ✅** | 队列页显示「传输中 16.0MB / 100.0MB · 1.3MB/s」持续 |
| 4 | 暂停/取消 | **PASS ✅** | 暂停后「已暂停 24.0MB」、`.part` 25,624,576B 保留；取消后 `.part` 被删除（日志 `cancel … removed …big100.bin.part`） |
| 5 | 失败态用户可见反馈 | **未构造**（说明见下） | 原计划停服造错，但**停服即断 SSH 会话**，SFTP 页正确回退为「选择会话 / 尚未连接任何会话，先到「主机」页建立连接」+「去主机」按钮——该 fail-safe 本身已取证 `ui-11.xml`。失败态由 `fail()` → 队列「失败」+ `sftperror` 横幅承接，下轮用「只读远端目录」补证 |

### 新发现

| # | 现象 | 严重度 | 说明 |
|---|---|---|---|
| **F-18** | 取消/暂停错误文案缺分隔符：日志为「已在 **2562457617170432**B 处暂停」，实为 offset(25,624,576) 与 written(17,170,432) 直接拼接 | minor（文案） | `crates/easyssh-mobile-core/src/sftp_xfer.rs` 与双端绑定层 `format!("{}{}B", offset, written)` 少了 `/`；建议改为 `{}/{}/{}B`（已传/总量）或加分隔 |

### 收尾
`am force-stop` + `HOME`（前台=华为桌面）→ `pm clear`（Success）→ **APP 保留 versionName=5.3.7**；`adb reverse --remove-all`；PC 测试服已停；8MB 测试源与远端副本已删。

---

## 十六、CH-B 第二次尝试（2026-12-11 16:12–16:31，提前释放）

### 关键流程突破：`--ps term` 直启

上轮卡在「鸿蒙 `uitest inputText` 只能追加 + 传输 Tab/菜单不跳转」。本轮改用启动参数直连，**7 秒进终端**：

```powershell
hdc shell "aa start -a EntryAbility -b cn.easyssh.app --ps term 1 --ps termAuto 1 \
  --ps termHost 127.0.0.1 --ps termPort 2222 --ps termUser test --ps termPass test123 --ps termAuth password"
```
→ 顶栏 `●` + 「已连接 · pty/shell 已建立」。**注意必须带 `--ps termAuto 1`**，否则只预填表单不自连（首次实测验证）。

### 结果

| 项 | 结果 |
|---|---|
| 直启连接 | **PASS ✅**（7s，绕过建站 UI） |
| known_hosts 首连采集（回归） | **PASS ✅**：安全页显示 `127.0.0.1:2222 / SHA256:1VB/…`（截图 `harmony-mpw-dialog.jpeg`） |
| C-02 主密码 UI 渲染 | **PASS**：安全页有「主密码 · 未设置」+「设置主密码」+ 说明「与桌面版同一 Argon2id 派生（wrap:v3）…PIN 由主密码派生」 |
| C-02 设置主密码 | **FAIL ❌ 新缺陷 F-19**：点「设置主密码」无任何反应（对话框未弹出，连点两次 + 截图对比无变化） |
| C-01 下载/暂停续传 | **未执行**（阻塞于 F-20） |
| C-03 冲突弹层 | **未执行**（时间不足） |

### 新缺陷（鸿蒙 UI 接线）

| # | 现象 | 严重度 | 证据/线索 |
|---|---|---|---|
| **F-19** | 安全页「设置主密码」按钮点击无反应，`mpwDialog` 未弹出 | **major（阻断鸿蒙主密码）** | `harmony-mpw-dialog.jpeg`（点击前后同一画面）；`Me.ets` 中 `openMpwDialog()` 设 `@State mpwDialogOpen=true`，overlay 调用点在 `panel` 分支内、紧随 `pinDialog()`——怀疑与 pinDialog 同级的 overlay 在 securityPanel 的 Scroll 容器之外被裁掉，或 `@State` 变化未触发重建；下轮按「把 mpwDialog 提到与 pinDialog 相同层级并加日志」排查 |
| **F-20** | 终端溢出菜单点「SFTP 文件」无反应，`sftpOverlayOpen` 未生效；连续两次窗口复现 | **major（阻断鸿蒙 SFTP）** | `uitest` 点击 (900,1348) 后布局树无 `本地/远程` 面板；`TerminalPage.ets:2984` 的 `menuItem(... sftp ...)` → `onMenuSftp` → `this.sftpOverlayOpen = true`，对应 overlay 在 `build()` 尾部 `if (this.sftpOverlayOpen && this.connected && !this.isLandscape)`——怀疑竖屏 `!isLandscape` 分支外的覆盖层未被渲染，或菜单项 onClick 被遮罩层先消费 |

> 共同特征：两处都是「子面板/覆盖层里的按钮 onClick 不生效」，疑似同一类 ArkUI 覆盖层层级问题，建议合在一起排查（先在其中一处加 hilog 打印确认 onClick 是否触发）。

### 收尾
`aa force-stop` → `bm clean -c` 与 `-d`（均 success）→ `ps` 无 easyssh 进程 → **APP 保留未卸载**；`hdc fport rm` 清空（`fport ls = Empty`）；PC 侧 asyncssh 测试服已停。

---

## 十七、F-19 / F-20 探针定位（2026-12-11 16:18–16:20，待窗口验证）

真机两次复现「点了没反应」后，先用**可观测化**替代盲猜：

| 探针位置 | 代码 | 判读 |
|---|---|---|
| `Me.ets::openMpwDialog` 首行 | `hilog.info(0, TAG, 'mpw open mode=%{public}s open=%{public}s', mode, String(this.mpwDialogOpen))` | 出现该行 → onClick 已触发（问题在弹层渲染）；不出现 → 点击未送达（层级/遮挡/可点区域） |
| `TerminalPage.ets::onOpenSftp` 首行 | `hilog.info(0, TAG, 'onOpenSftp connected=%{public}s landscape=%{public}s', …)` | 同上，并同时给出 `connected/isLandscape` 现场值，可判断是否走了 `sftpOverlayOpen` 分支 |

产物：`entry-default-signed.hap` **10,546,799B**（16:19:46，含探针，BUILD SUCCESSFUL）。

**下一步（15 分钟窗口）**：装新 HAP → `--ps term 1 --ps termAuto 1` 直启 → 点「SFTP 文件」→ `hdc shell "hilog -x | grep onOpenSftp"`；再进安全页点「设置主密码」→ `hilog -x | grep 'mpw open'`。依据结果二选一：
- **未触发** → 查覆盖层遮挡 / 可点区域（两者都在「二级面板/浮层」内，怀疑同一层问题）；
- **已触发** → 查弹层渲染（对比已可用的 `otaUpdateDialog` 结构逐项比对，或把弹层改为 `bindContentCover`/`bindSheet` 这类系统弹层）。

**同时挂账（不随本轮修）**：F-18 文案（`{offset}{written}B` 缺分隔符）——改的是 `easyssh-mobile-core`，需重编双端 `.so`，攒到下一次原生变更一起发。

### 十七·补：F-20 结构级修复（16:24–16:28，含探针，待窗口复验）

静态定位到高置信根因并已改结构：

```
旧（F-20）                                 新
Column                                      Column
├ Row().height(46) 占位                      ├ Row().height(46) 占位  .onClick(关菜单)   ← 关闭职责移到这里
└ Row()                                     └ Row()                     ← 不再绑 onClick（原来在这里，吞掉子项点击）
   ├ Blank()                                   ├ Blank()
   └ Column{ 9 个 menuItem }                  └ Column{ 9 个 menuItem } .hitTestBehavior(Block)
   .onClick(关菜单)   ← 父级先消费点击
```

依据：真机两次点击后**菜单关闭但动作未执行**，与「父容器 onClick 先消费事件」的表现完全一致（`TerminalPage.ets:3012` 旧代码）。
同时保留 hilog 探针（`onOpenSftp connected=… landscape=…`），窗口内可**双向验证**：若仍打不开，探针会告诉我们 onClick 到底有没有跑到。

误伤回退：同批替换曾波及 `drawerOverlay` 的占位行（给抽屉顶栏加了无关的 `menuOpen` 关闭），已回退；全量核对 12 处浮层关闭 onClick 均保留（`sftpDrawerOpen/selectionMode/sessionDrawerOpen/menuOpen/subMenu/sftpOverlayOpen`）。

产物：`entry-default-signed.hap` **10,547,7xxB**（16:28，BUILD SUCCESSFUL，探针 + F-20 结构修复）。

### 十七·再补：F-19 / F-20 修复尝试（16:36–16:38，HAP 10,553,608B 待验）

**A. 先试了根治方向，本机不可用**
```ts
Web({...}).renderMode(webview.RenderMode.NODE_LAYER)
```
编译报错：`Property 'renderMode' does not exist on type 'WebAttribute'` + `Property 'RenderMode' does not exist on type 'typeof webview'`（本机 SDK 无此 API）→ 已回滚。根因假设（ArkWeb 独立渲染层吞上层触摸）仍保留，需换 SDK 版本或改 `bindSheet` 才能根治。

**B. 落地的两条务实修复（绕过，不是根治）**

| 缺陷 | 修复 | 依据 |
|---|---|---|
| **F-20** 终端浮层菜单项点不动 | 顶栏新增 `📁` **直达 SFTP** 按钮（不经过浮层菜单） | 真机已证：顶栏 `⋮/📢/⌕` 点击可靠；菜单项不可靠 |
| **F-19** Me 页 Button 点不动 | `btn2()` 从 `Button(label)` 改为 `Row{Text} + onClick`（圆角底 + 居中文字，视觉等价） | 同页 `navRow`（Row+onClick）真机点击正常，`Button` 不触发 |

> `btn2` 被「设置主密码 / 导入密钥 / 生成密钥 / OTA / 取消确认」等多处复用，本改动一并覆盖这些按钮。

**产物**：`entry-default-signed.hap` **10,553,608B @16:37:34**，BUILD SUCCESSFUL（仅 ArkTS，无 native 变更）。

**待验（一次 8–10min 窗口可全部覆盖）**
1. 顶栏 `📁` → SFTP 面板是否弹出（F-20）；
2. 我的→安全→「设置主密码」→ 是否弹框（F-19）；
3. 若 1 通 → 直接跑 C-01：下载 100MB → 队列页暂停→继续 →（鸿蒙沙箱内无法 sha256，以「已完成 + 本地列表 100.0MB」判定）。

### 十七·三补：CH-B 定点复验（17:55–17:02）——F-20 真因改写

**实测（HAP 10,553,608B，`--ps term 1 --ps termAuto 1` 直启）**

| 观测 | 结果 |
|---|---|
| 顶栏 `📁` 按钮存在且**点击有效** | ✅ hilog 探针实录：`onOpenSftp connected=true landscape=false` |
| 点击后 SFTP 面板是否出现 | ❌ **不出现**（布局树仍只有终端内容） |

**结论修正**：F-20 不是「点击送不到」，而是 **`sftpOverlay()` 被渲染但不占空间/被裁掉**。布局证据：7 个浮层（对话抽屉/溢出菜单/字号/皮肤/chips/SFTP/字号角标）写在 `Column(){ … }` **内部**（`TerminalPage.ets:2765-2786`），而该 Column 的前序子节点已用 `layoutWeight(1)` 吃掉全部高度；浮层根容器虽声明 `height('100%')`，在 Column 流式布局里只能拿到 0 剩余空间 → 不可见（也解释了「菜单项点不动」：可点区域与视觉错位）。

**正确修法**：把浮层移出 `Column`、作为外层 `Stack()` 的子节点（`.alignContent(Alignment.TopStart)` 本就是 Stack 修饰符）。

**本轮未完成该重构**：文本级搬移两次导致 ArkTS 括号/缩进失衡（`Declaration or statement expected` / `build 只能有一个根节点`），已回滚到可编译状态并保留探针与 📁 入口。正确做法应是**按 AST 级重构**（读 structure → 生成新 build 体 → 单次写入 → 编译验证），留给下一次带窗口的集中改动，避免在真机时间片里做结构手术。

**当前可编译产物**：`entry-default-signed.hap` 10,553,616B @16:59:13（含 📁 入口 + 探针 + 菜单父级 onClick 修复，**不含**浮层层级重构）。

### 十七·四补：F-20 **已修复并真机确认**（17:01–17:10）

**改法（正确解）**：不再跟 Column 流式布局较劲，改用**系统内容弹层**：

```ts
Text('📁')
  .onClick(() => { this.onOpenSftp(); })
  .bindContentCover($$this.sftpOverlayOpen, this.sftpSheet(), { modalTransition: ModalTransition.DEFAULT })
```

新增 `@Builder sftpSheet()`（复用 `sftpPanel()`，`height('100%')` + 深色底），弹层由系统托管，不参与页面 Column 的高度分配。

| 断言 | 结果 | 证据 |
|---|---|---|
| 点顶栏 `📁` 弹出 SFTP 面板 | **PASS ✅** | 截图 `docs/it-v535b/bindcover.jpeg`：显示「SFTP 文件 / /etc / 列目录 / 暂无条目（先列目录）/ 本地上传 / 列本地 0」 |
| hilog 探针 | `onOpenSftp connected=true landscape=false`（17:01:54） | 证明入口点击链路正常 |
| 面板内「列目录」可执行 | **PASS ✅**（有真实返回/报错，非无响应） | `sftp-list.jpeg`：`sftp: read_dir /etc: No such file` |

> 注意：`uitest dumpLayout` **抓不到 bindContentCover 的弹层节点**（属独立模态层），本轮靠截图判定；后续自动化验收须以截图/OCR 为准。

**产物**：`entry-default-signed.hap` **10,557,767B @17:01:35**，BUILD SUCCESSFUL（bindContentCover 版）。

### 新发现 F-21（minor→体验）

SFTP 面板**默认路径写死 `/etc`**，而测试服根为 `ftproot`（无 `/etc`）→ 首次打开必报 `read_dir /etc: No such file`，用户需手改路径才能用。建议默认 `/`（或会话 home），并在失败时回退 `/`。

### 仍未完成

- **C-01/C-02/C-03（鸿蒙）**：本轮只验到「面板能打开、列目录有真实响应」；下载 100MB、队列页暂停→继续、主密码设置、WebDAV 冲突弹层仍需下一窗口（约 10 分钟，路径：📁 → 路径改 `/` → 长按 big100.bin → 下载 → 队列暂停/继续）。
- **F-19**：`btn2` 已改 Row，但本轮未进 Me 页验证（时间用尽）。

### 十七·五补：F-19 / F-20 / F-21 三项真机 PASS + 新缺陷 F-22（17:05–17:14）

| 项 | 结果 | 证据 |
|---|---|---|
| **F-21** 默认路径 | **PASS** | 面板默认 `/`，「列目录」直出 `big.bin 524288B`、`big100.bin 104857600B`、`welcome.txt 47B`（`f21-list.jpeg`） |
| **F-19** 设置主密码 | **PASS** | hilog `mpw open mode=set open=false`；截图 `f19-mpw.jpeg` 显示「设置主密码 / 新主密码（≥8 位）/ 确认新主密码 / 取消 / 保存」→ `btn2` 由 Button 改 Row 的修法有效 |
| **F-20** SFTP 入口 | **PASS**（前一轮确认） | `bindContentCover` 弹层，`bindcover.jpeg` |
| **C-01** 下载/续传 | **FAIL → F-22** | 见下 |

**F-22（major，新）**：鸿蒙 SFTP 面板「下载」仍走 16MB 上限旧接口。

```
17:05:33  sftp dl begin /big100.bin
17:05:40  sftp dl fail: sftp: /big100.bin 超过大小上限 16777216 字节
```

根因：`TerminalPage.sftpDownload()` 写死 `bridgeMod.sftpDownload(s, remote, local, 16*1024*1024)`，而 C-01 的「8GiB + `.part` 续传 + 取消」能力在 `TransferHub`（`TransferQueue.ets`）里，**该入口没有接过去**。

**修复**（已改，BUILD SUCCESSFUL，HAP 10,557,688B）：

```ts
// 原：const n = await bridgeMod.sftpDownload(s, remote.trim(), local, 16 * 1024 * 1024);
const id: number = TransferHub.enqueue('down', name, remote.trim(), local, 0, s);
hilog.info(0, TAG, 'sftp dl enqueue id=%{public}d %{public}s', id, remote.trim());
return `OK|${local}|0`;
```

`TransferHub.pump()` 内部以 `MAX_XFER_BYTES = 8GiB`、`resume=true` 调 `sftpDownloadResumable`，并按 `onProgress("p:<got>:<total>")` 回填进度；暂停走 `sftpTransferCancel('x'+id)` 保留 `.part`，继续按 `.part` 长度续传。

> 同理：`sftpUpload()` 仍是 16MB 旧接口，待后续按同样方式接 `TransferHub.enqueue('up', …)`。

### 十七·六补：F-24 已修（PASS）+ 新缺陷 F-25（17:17–17:24）

**F-24（弹层关不掉/Back 断连）真因与修复**

原实现（`TerminalPage.onBackPress`）:
```ts
onBackPress(): boolean {
  if (this.connected || this.busy) { this.bridge.disconnect(); return true; }   // 只要连着就断
  return false;
}
```
→ 在 SFTP 弹层里按返回键**直接断开会话**，顶栏变 ○ 回连接表单，之后 `←` 也退不出去。

修复为优先级链：`SFTP 弹层 → 子菜单 → 溢出菜单 → 会话抽屉 → 最后才 disconnect`；并把弹层 `✕` 点击区由文字宽度放大到 **44×44**。

**真机验证：PASS** —— 按返回后弹层关闭、顶栏仍 `●`、dump 中「已连接 · pty/shell 已建立」仍在（`docs/it-v535b/f24-after-back.jpeg` / `y1.json`）。

**C-01 判据 ②③④ 仍未取证，真因换成 F-25**

**F-25（major，UX/可达性）**：鸿蒙端**进入终端路由后无法到达底部「传输」Tab**——
- 顶栏 `←` → 直接断连（○ 回连接表单）；
- 系统返回（Back）→ 一路退到 App 外（实测落到短信 App）；
- 冷启只会恢复到终端表单路由，Tab 栏不可见。

后果：**传输进行中用户看不到队列、也无法暂停**——正是 C-01「暂停→继续」要覆盖的场景。另沙箱 `ls /data/storage/el2/base/haps/entry/files/sftp/` 为 `Permission denied`，文件侧也无法核对落地大小。

**F-25 修复方案（已按方案 1 实施，HAP 10,572,710B @17:21，BUILD SUCCESSFUL，待真机验）**

1. **在 SFTP 弹层里加「传输任务」区**（最小改动）：弹层底部追加 `TransferHub` 任务列表（名称/方向/百分比/已传字节）+「暂停 / 继续 / 取消」三个按钮，直接复用 `TransferHub.pause(id)` / `resume(id)` / `cancel(id)`；
2. 或在顶栏加 `⤓` 按钮，用 `bindContentCover` 打开同样的任务列表（与 F-20 同一套模态机制，已验证可用）；
3. 长期：把「传输」做成终端页内可侧滑的抽屉，彻底消除路由互斥。

**验收（F-25 修好后一次跑完）**
①点 big100.bin 下载 → ②弹层任务区显示已传字节持续增长且 **越过 16,777,216** → ③点「暂停」字节停住、`.part` 保留 → ④点「继续」从断点续到 100%（总字节 104,857,600）→ ⑤上传 `big.bin` 后远端字节数与源一致。

**F-25 实施方案（已完成编码）**

在 `sftpSheet()`（已验证可用的 `bindContentCover` 弹层）里嵌入 `xferSection()`：

- 遍历 `TransferHub.all()` 渲染每个任务：`↓/↑ 名称`、`百分比 · 已传/总量`；
- 按状态给按钮：`Running → 暂停`、`Paused/Queued → 继续`、任何状态都有 `取消`；
- 右上「刷新」按钮通过 `@State xferTick` 递增触发重建（ArkUI 里 ForEach 依赖数组引用，静态 hub 需要外部触发）；
- 新增 `fmtB()` 做 KB/MB 显示。

这样**不需要离开终端路由**就能看到进度并暂停/继续，绕开 F-25 的路由互斥。产物：`entry-default-signed.hap` **10,572,710B @17:21:47**，BUILD SUCCESSFUL。

**下一窗口验收清单（12 分钟，五条一次跑齐）**
1. 📁 → 点 `big100.bin` 下载；
2. 弹层底部「传输任务」区出现该任务，`已传字节`持续增长并**越过 16,777,216**；
3. 点「暂停」→ 字节停住、状态变「已暂停」；
4. 点「继续」→ 字节从断点继续增长 → 到 `100% / 104.9MB`；
5. 关弹层回终端，Upload `big.bin` → 远端字节数与源一致（524,288B）。

---

## 十八、19:43–20:14 两个窗口的关键进展

### E6 扫码接力（安卓）真机 PASS

- 主机页右上「接力」→ 弹层「扫码接力导入」
- 输入 `easyssh://handoff?v=1&name=relayE6&host=127.0.0.1&port=2222&user=test&auth=password` → 点「解析」
- **预览 `relayE6  test@127.0.0.1:2222` +「已解析」**
- 点「保存并连接」→ **主机编辑页预填全部正确**（名称/主机/端口/用户名/备注「扫码接力」）
- 取证：`docs/it-e5/ui-04.xml`~`ui-07.xml`

### C-02 主密码保存（鸿蒙）真机 PASS

- 安全页从「未设置」→ **「已设置 · 已解锁」**，按钮变为「立即锁定 / 修改主密码」
- 取证：`docs/it-v535b/c02-done.jpeg` + `p6.json`/`p7.json`（两输入框各自独立填充 12 位）

### 突破：IME-safe 输入法（鸿蒙 uitest 输入不可靠的通用解法）

`uitest uiInput inputText` 在「弹层内多输入框」场景会把内容灌进同一字段（IME 顶起导致坐标漂移）。正确做法：

1. 点第一个框 → `inputText`
2. **`uitest uiInput keyEvent Back`** 收起键盘（弹框不会关）
3. **重新 `dumpLayout`** 拿到第二个框的新坐标（不要复用旧坐标）
4. 点第二个框 → `uitest uiInput text <内容>`
5. 再 Back 收键盘 → 重新 dump 取「保存」按钮坐标 → 点击

> 该技巧已在 C-02 上跑通，后续所有鸿蒙表单类验证沿用。

### 仍未完成（鸿蒙四项）

C-02 冷启解锁、C-01⑤ 上传、C-03 WebDAV 冲突、E6 鸿蒙版 —— 已排入下一窗口（见 `req-mxixlzxp-kl1gtv`）。
