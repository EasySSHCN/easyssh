# EasySSH OTA CH-A 纯净模式关闭后系统安装链路复验报告（最终 PASS）

- 日期：2026-12-20（第一轮 09:09–09:15 `req-mxv5exqx-h0r0zv`；第二轮 09:23–09:31 `req-mxv5wlvd-wqi16n`）
- 通道：CH-A（`adb -s PQY0221128016894`，NOH-AN00，Android 12 / EMUI），仅此一台设备
- 结论：**PASS** —— 应用内 OTA 下载/SHA-256 校验 → 系统安装器「继续安装」→ 华为帐号密码页（**由 LB 手动输入并确认**）→ 系统提示「安装成功」→ `cn.easyssh.app` 升级为 **versionName=5.4.1 / versionCode=5040100** → 冷启后 About 页显示 `v5.4.1 (5040100)` → 权限还原与收尾完成。
- 凭据纪律：子代理**未输入/猜测/读取/记录**任何凭据；密码页 XML 中的密码框文本已脱敏为 `[REDACTED]`；华为帐号密码仅由 LB 手动输入。

---

## 一、最终通过复验（第二轮，09:23–09:31）

### 1. 预检与 5.4.0 基线（PASS）
- `adb devices -l`：`PQY0221128016894  device product:NOH-AN00 model:NOH_AN00 device:HWNOH`（在线）。
- `dumpsys window`：`mDreamingLockscreen=false`；`dumpsys power`：`mWakefulness=Awake`（解锁、桌面）；未锁屏。
- 初始应用状态：`versionName=5.4.0`、`versionCode=5040000`、`lastUpdateTime=2026-12-20 09:10:02`；`appops get ... REQUEST_INSTALL_PACKAGES` → `deny`（**权限原状态=关**）；`adb reverse --list` 空；无 EasySSH 进程。
- `install -r -d EasySSH-android-5.4.0.apk` → `Success`（versionName 5.4.0 / 5040000 复核）；LaunchState=COLD，TotalTime 408ms；通知权限本轮首次启动不再弹窗（上一轮已允许）。
- 证据：`step6-install-540.log`、`step6-launch.log`、`step6-ui-01-launch.xml`、`step6-ui-02-perm.xml`

### 2. 关于页 / Beta / 官方源（PASS）
- 动态定位：底部第 4 个标签「我的」父容器 `[882,2208][1152,2256]` → 点 (1017,2232)；再点「关于」行 (576,2157)。
- About 页原文：`v5.4.0 (5040000)`；`官方更新源：https://easyssh.cn/ota/mobile/manifest.json`（与预期一致）；`Beta 渠道` 开关 `[900,1323][1056,1467]` `checked=false` → 点击 → 复核 **`checked=true`**。
- 证据：`step6-ui-03-mine.xml`、`step6-ui-04-about-prebeta.xml`、`step6-ui-05-beta-on.xml/.png`

### 3. 检查更新 → 下载 5.4.1（PASS）
- 点「检查更新」(576,819) → 弹层原文：`发现新版本 v5.4.1`、`版本号 5040100 · 2026-12-20T00:03:58Z · 安装包 15.77 MB`、`签名公钥指纹 949e8a210e041e46`；按钮 `取消` / `下载并安装`。
- 点「下载并安装」(841,1470)：6s 后 `下载中 15%`，20s 后 `下载中 76%`，之后下载完成。
- **外部操作说明**：下载完成后的「允许安装应用」开启（09:27:44 appops 变 `allow`）、返回应用「安装」、「继续安装」确认及密码输入均由 LB 在设备侧手动完成，非子代理触发；子代理在接入密码页时按要求立即停手。原状态（`deny`，09:23:53）已记录，便于收尾还原。
- 证据：`step6-ui-06-check-update.xml/.png`、`step6-ui-07-downloading.xml`、`step6-ui-08-download-done.xml/.png`、`step6-ui-09-download-done.xml/.png`

### 4. 华为帐号密码页（停手留证）→ LB 手动完成安装（PASS）
- **09:28:06** 前台：`com.huawei.hwid/com.huawei.hms.runtimekit.stub.HMSKitStandardC2NETransparentActivity1`；界面原文：
  - `输入帐号密码`
  - `输入帐号<已掩码> 的密码。`
  - `密码` / `显示密码` / `忘记密码？` / `取消` / `确定`
  - 该页为安全窗口：`screencap` 两次均 0 字节。
- 子代理动作：**停住**，未输入/猜测/读取凭据，未点 `确定`/`取消`/`返回`，未按电源键；保存 XML 与前台证据，写入 `WAITING_FOR_LB.txt`。
- **09:28:30**（LB 手动输入密码并点确定后）：`dumpsys package cn.easyssh.app` → `versionName=5.4.1`、`versionCode=5040100`、`lastUpdateTime=2026-12-20 09:28:30`。
- **09:28:46** 系统页 `com.huawei.appmarket/...InstallDistActivity` 显示 **`安装成功`**；页面同时出现「建议开启增强防护 [开启]」——**未点击**。
- 证据：`step6-waiting-huawei-pwd.xml`（密码框文本已脱敏）、`step6-waiting-huawei-pwd-foreground.txt`、`step6-waiting-huawei-pwd.png`(0B)、`WAITING_FOR_LB.txt`、`step6-after-lb-install-success.txt`、`step6-ui-13-post.xml/.png`

### 5. 安装后启动与版本核对（PASS）
- `am start -W -n cn.easyssh.app/.MainActivity` → `Status: ok`、`LaunchState: COLD`、`TotalTime: 392ms`、前台 `cn.easyssh.app/.MainActivity`。
- 「我的 → 关于」页原文：**`v5.4.1 (5040100)`**；官方更新源仍为 `https://easyssh.cn/ota/mobile/manifest.json`。
- `dumpsys package` 复核：`versionName=5.4.1`、`versionCode=5040100`、`lastUpdateTime=2026-12-20 09:28:30`。
- 证据：`step7-launch-541.log`、`step7-ui-01-launch.xml/.png`、`step7-about-541.xml/.png`、`step7-version.txt`

### 6. 还原「安装未知应用」权限（PASS，仅还原这一项）
- 打开 `android.settings.MANAGE_UNKNOWN_APP_SOURCES`（`package:cn.easyssh.app`，即 EasySSH 的「允许安装应用」页）。
- 还原前：UI 开关 `[930,660][1074,804]` `checked=true`；`appops get` → `allow`。
- 点开关 (1002,732) 后：UI `checked=false`；`appops get` → **`deny`**（回读一致）。
- 证据：`step7-permission-restore.log`、`step7-ui-03-perm-before.xml/.png`、`step7-ui-04-perm-after.xml/.png`

### 7. 收尾（PASS）
| 收尾项 | 结果（09:30:31 现场回读） |
|---|---|
| 退出/清数据/回桌面 | `am force-stop cn.easyssh.app` → `pm clear cn.easyssh.app`（`Success`）→ `input keyevent KEYCODE_HOME` |
| 保留 5.4.1 未卸载 | `versionName=5.4.1`、`versionCode=5040100`、`lastUpdateTime=2026-12-20 09:28:30` |
| 进程 | `ps -A \| grep cn.easyssh.app` → 无 |
| 前台 | `mCurrentFocus=Window{4f5d27e ... com.huawei.android.launcher/...UniHomeLauncher}`（华为桌面） |
| 设备状态 | `mWakefulness=Awake`、`mDreamingLockscreen=false`（解锁桌面） |
| 权限 | `REQUEST_INSTALL_PACKAGES: deny`；`adb reverse --list` 空 |
| 设备临时文件 | `/sdcard/ui.xml` 已删（`UIXML_EXISTS=0`） |
| 纯净模式 | **全程未触碰**；安装成功后页面上的「建议开启增强防护 [开启]」也未点击（留给 LB 恢复设置） |

- 证据：`step7-cleanup.log`、`step7-final-home.png`

---

## 二、第一轮记录（09:09–09:15，`req-mxv5exqx-h0r0zv`，BLOCKED，历史留档）

- 5.4.0 基线安装、Beta 开启、官方源确认、检查更新/下载/SHA 校验、未知来源授权、系统 `InstallStaging` 与 `InstallDistActivity` 均通过且出现「继续安装」。
- 勾选「已了解此应用未经检测…」确认项后点「继续安装」→ 进入 `com.huawei.hwid/...HMSKitStandardC2NETransparentActivity1` 华为帐号密码页；因当时无凭据手动输入，按指令停手并回报 **BLOCKED**；未输入凭据、未重试。
- 已收尾：权限还原关（`appops deny`）、force-stop + pm clear + HOME、保留当时版本 5.4.0、设备解锁桌面、`adb reverse` 空、纯净模式未触碰。
- 证据：`step1-install-540.log`、`step2-launch-540.log`、`step2-ui-01…05`、`step3-ui-01…08`、`step4-ui-01…07`、`step5-*`（详见本目录）。

---

## 三、排除项（证伪记录）

- **排除锁屏/离线**：预检 `adb devices` 在线、`mWakefulness=Awake`、`mDreamingLockscreen=false`；交互全程生效。
- **排除纯净模式在按钮层拦截**：`InstallStaging` 与 `InstallDistActivity` 两页均出现可点击的「继续安装」；点击后进入华为帐号页并最终安装成功（第二轮）。安装成功页出现「建议开启增强防护 [开启]」后未点击，纯净模式开关未动。
- **排除应用侧下载/校验失败**：弹层显示 5040100 / 15.77MB / 公钥指纹 `949e8a210e041e46`；下载进度 15%→76%→完成；安装后 About 页与 `dumpsys package` 均为 5.4.1/5040100。
- **排除「未知来源权限未开」**：安装前 `appops=allow`；收尾还原后 `appops=deny` 且 UI `checked=false`。
- **排除子代理读取/记录凭据**：子代理未输入、未点密码页任何按钮；保存的 XML 已将密码框文本脱敏为 `[REDACTED]`；凭据由 LB 手动输入。
- **未验证项**：纯净模式增强防护的最终状态由 LB 负责恢复，不在本窗口核验范围。

---

## 四、证据文件清单（本目录）

- 第二轮（最终 PASS）：`step6-install-540.log`、`step6-launch.log`、`step6-ui-01…13`（xml/png）、`step6-waiting-huawei-pwd.xml`（密码已脱敏）、`step6-waiting-huawei-pwd-foreground.txt`、`step6-waiting-huawei-pwd.png`、`step6-after-lb-install-success.txt`、`WAITING_FOR_LB.txt`、`step7-launch-541.log`、`step7-ui-01-launch.*`、`step7-ui-02-mine.xml`、`step7-about-541.xml/.png`、`step7-version.txt`、`step7-permission-restore.log`、`step7-ui-03-perm-before.*`、`step7-ui-04-perm-after.*`、`step7-cleanup.log`、`step7-final-home.png`
- 第一轮（历史）：`00-initial.png`、`step1-*`、`step2-*`、`step3-*`、`step4-*`、`step5-*`
