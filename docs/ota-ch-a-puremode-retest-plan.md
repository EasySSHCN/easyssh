# CH-A 纯净模式重试方案（若 LB 允许；待执行计划，2026-12-20）

- 性质：**只写文档与脚本；本轮未执行、未连接设备、未改系统/设置、未构建、未发布**。文中参数、命令与脚本分支均为 **[待执行]** 模板，必须在 LB 明确批准且 CH-A 审批 active 后才可按本文执行。
- 配套脚本：`tools/ota-cha-puremode-retest.ps1`（默认只做只读预检 + 打印步骤；真正执行必须显式 `-Execute -ApprovedByLB -ApprovalRef <LB批准记录>` + 交互式二次确认）。
- 背景：`docs/ota-cha-test-20261220.md` 记录 CH-A 上 OTA 检查/下载/SHA-256/预检/掀起系统安装器均 PASS，但系统安装被华为“纯净模式增强防护”阻断（“应用备案状态未知/仅支持安装经过华为应用市场安全检测的应用”，仅“查找类似应用/取消安装”）。本方案只验证“若临时关闭纯净模式增强防护，系统安装器是否能完成 5.4.0→5.4.1 的 OTA 安装闭环”，不改变任何 OTA 代码/清单。

## 一、硬前置（任一不满足即 ABORT，不做任何修改）

| # | 前置 | 检查方式 |
|---|---|---|
| 1 | **LB 明确批准本次重试**（含关闭纯净模式增强防护的授权） | 批准记录先落台账/inbox；执行命令必须带 `-ApprovedByLB -ApprovalRef <记录>`，否则脚本直接 BLOCKED（exit 非零） |
| 2 | **CH-A 通道审批 active** | 执行前查 `coord_status`（CH-A=active）+ `真机通道监管.md` 批复列/登记；结束后 `coord_release` 并台账追加释放行 |
| 3 | 设备正确 | serial **强制固定 `PQY0221128016894`**（脚本 `-Serial` 传其它值直接失败，不提供 override）；`adb devices -l` 中必须为该 serial 且状态 `device`；`adb -s PQY0221128016894 get-state` 返回 `device` |
| 4 | 设备可用状态 | 屏幕唤醒（`dumpsys power` 含 `mWakefulness=Awake`）、未锁屏（`mDreamingLockscreen`/`mShowingLockscreen` 非 true，前台非 keyguard/NotificationShade） |
| 5 | 非项目状态即 ABORT | 当前前台包必须是 `cn.easyssh.app` 或华为桌面（`com.huawei.android.launcher`）；其它项目/设置/锁屏/无法解析前台 → ABORT |
| 6 | reverse 初始为空 | `adb -s PQY0221128016894 reverse --list` 必须为空；非空说明可能其他会话在用 → ABORT（**禁止 `--remove-all`**） |
| 7 | 基线包核对 | `dist/release/EasySSH-android-5.4.0.apk` 存在，大小 `16532779`，SHA-256 `5d5ecd90243b730aed975ab2b2298bd8cf8eb4a0ebe4bc6a2d5581652a846002`（不符 → ABORT） |
| 8 | 不碰其它项目/系统设置 | 只按本方案动“纯净模式增强防护”开关与 OTA 必需的应用权限；不装驱动、不改其它系统设置、不重启设备、不删其它文件 |
| 9 | 遇到账号/密码即停 | 任何界面出现账号/密码/验证码/登录/指纹/人脸等，**立即 STOP 并回报，不尝试密码、不猜路径** |

脚本预检（只读，不修改设备）命令：
```powershell
Set-Location 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH'
powershell -NoProfile -ExecutionPolicy Bypass -File tools\ota-cha-puremode-retest.ps1
# 输出 PRECHECK=PASS / PRECHECK=FAIL reason=...；本命令只读，不修改设备；本期未运行。
```

## 二、允许的操作边界（仅此）

1. **仅临时关闭华为“纯净模式增强防护”**。
   - 具体菜单以设备实际 UI 为准：先 `uiautomator dump` 定位“纯净模式/增强防护”文本，再在**同一垂直区域**（标签 bounds 上下各 14px 容差）找 `checkable=true`/`Switch`/`ToggleButton`/`CheckBox` 候选，并按可点击目标 bounds 归并；**必须唯一绑定到标签所在行的控件**，否则 STOP。
   - 先记录关闭前开关状态（截图 + XML：`01-puremode-before.png/.xml`）；若本来已关闭，记录后直接继续，不切换。
   - **发出切换动作前**即置 `PureModeTouched` 标志（原状态为 ON 时），确保切换中途任何异常/finally 都会尝试恢复到原状态。
   - 关闭后立即记录关闭状态截图 + XML（`02-puremode-off.png/.xml` + `02b-puremode-off-verify.xml`），确认开关为 OFF。
   - 若 `uiautomator dump` 找不到“纯净模式/增强防护”、无法唯一定位绑定开关、或出现密码输入框/明确账号登录文案/华为账号登录包 → **STOP，回报实际 dump 文本，不猜路径、不尝试密码**；不对设置页普通“密码/华为账号”菜单词误停。
   - 每步操作（含点击、等待循环）前复查 `Awake/Locked`，锁屏/息屏立即 STOP 并尝试恢复纯净模式（恢复失败明确标 `PUREMODE_RESTORE=FAIL`，需人工恢复）。
   - 不修改纯净模式之外的任何系统设置；不重启、不清系统数据、不装/删系统应用。
2. OTA 链路中仅允许：
   - 临时开启“安装未知应用”（如系统出现“去授权”页），并在收尾/失败时还原关闭；
   - `adb install -r -d dist\release\EasySSH-android-5.4.0.apk` 安装 5.4.0 基线（**不卸载 APP**；若失败即 STOP，不自动卸载/重装，需人工评估并记录）；
   - 对 `cn.easyssh.app` 执行 `am force-stop`、`pm clear`、启动 APP、正常点击 OTA 流程按钮；
   - 截图/UI dump/logcat 取证。
3. **禁止**：改 OTA 清单/签名/服务器/官网；改其它项目数据；执行 `adb reverse --remove-all`；删除他人 reverse 映射；修改系统纯净模式以外的开关；卸载 APP（除非 LB 另行批准重装基线且留痕）；在设备上安装非本项目 APK。

## 三、重试步骤（对应脚本 `-Execute` 分支）

> 以下为 [待执行]；脚本在每步先 dump 检查文本/状态，失败即 STOP；所有截图/XML/logcat 写入 `docs/it-v535b/ota-cha-puremode-retest/`。

1. **记录关闭前状态**：进入设置（`am start -a android.settings.SETTINGS` → dump 找“纯净模式”，如无则先找“系统和更新”），截图 `01-puremode-before.png` + XML；记录开关状态（ON/OFF）。
2. **临时关闭**：仅当原状态 ON 时点击开关并按实际弹窗确认（若弹窗需账号/密码 → STOP）；验证 OFF，保存 `02-puremode-off.png` / `02b-puremode-off-verify.xml`。原状态 OFF 则只留证不切换。
3. **确认/安装 5.4.0 release 基线**：
   - `dumpsys package cn.easyssh.app | grep -E 'versionName=|versionCode='` 核对是否 5.4.0/5040000；
   - 不是则执行（不卸载）：
     ```bash
     adb -s PQY0221128016894 install -r -d "B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\dist\release\EasySSH-android-5.4.0.apk"
     ```
     成功后再核 versionName=5.4.0/versionCode=5040000；失败则 STOP（不卸载、不改更多设置）。
   - `am force-stop cn.easyssh.app` → `pm clear cn.easyssh.app` → 启动 APP（`monkey -p cn.easyssh.app -c android.intent.category.LAUNCHER 1`）。
4. **开 Beta → 检查更新**：UI dump 按文本精确点击“我的”→“关于”；在 About 页定位文本 **`Beta 渠道` 的 bounds**，在同一垂直区域找唯一与标签绑定的 checkable/CheckBox/Switch 控件（按可点击目标 bounds 归并；候选不唯一/找不到立即 STOP）；记录操作前后 `checked`（`12-beta-before.txt`/`12-beta-after.txt`），仅当 OFF 时点击并确认变为 ON；随后精确点击可点击按钮“检查更新”；等待“发现新版本 v5.4.1”（versionCode 5040100）弹窗；保存 `12-beta-on.png`、`14-new-version-dialog.png` 等。
5. **下载**：精确点击可点击按钮“下载并安装”；下载/校验完成后现行 APP 会**自动拉起系统安装器或权限引导**，因此轮询三种状态任一出现即继续：① About 页“安装包已下载/SHA-256 校验通过”且存在可点击“安装”按钮（仅作回退）；② 权限引导（“去授权/需要允许安装未知应用”）；③ 系统安装器/权限页前台（packageinstaller/installer/permissioncontroller/settings）。不再只等 About 页面文本；保存 `16-download-stage.png`；超时 STOP。
6. **安装**：系统安装器/权限页/About 安装按钮：
   - 若出现“去授权”可点击按钮：点击后进入授权页，定位“允许来自此来源的应用/安装未知应用”标签绑定的唯一开关；**点击前先记录原状态并置 `InstallPermissionTouched`**；开启后返回重试；
   - 所有按钮文本使用精确锚定（`^(安装|继续安装|立即安装|确定|去授权)$` 等）+ 可点击节点（自身或可点击祖先），排除“安装包已下载…”“安装来源…”等非按钮文本；
   - 进入系统安装器（`InstallStaging`）→ 若仍显示“纯净模式/增强防护”拦截（出现“查找类似应用/取消安装”且无可点击“继续安装/安装”按钮）→ **立即 STOP、留证 `18-installer-puremode-blocked.png`、恢复纯净模式原状态并回报**；
   - 若正常：点可点击“继续安装/安装”（必要时二次确认）→ 保存 `19-installer-*.png`；若匹配到多个可点击按钮 → STOP 不盲点。
7. **等待完成并核对**：轮询 `dumpsys package` 直到 `versionName=5.4.1`、`versionCode=5040100`；保存 `20-dumpsys-package-installed.txt`、`20-installed.png`；启动 APP 留证 `21-app-after-install.png`；保存 `22-logcat-ota.txt`。若超时未变 → STOP `20-install-not-confirmed.png`。
8. **收尾**（见第四节）。

## 四、收尾（成功路径；必须逐项执行并留证）

1. **恢复纯净模式增强防护到关闭前状态**：若原状态 ON，按同一 UI 文本路径重新打开开关并确认；保存 `98-puremode-restored.png`（+ XML）；若恢复失败 → 明确记 FAIL 并人工恢复，不得谎称已恢复。原状态 OFF 则保持 OFF。
2. **清理 APP 状态**：`am force-stop cn.easyssh.app` → `pm clear cn.easyssh.app`（**只清数据、不卸载**）→ `input keyevent KEYCODE_HOME`；设备保留干净的 **5.4.1** APP 供 LB 使用。
3. **还原“安装未知应用”权限到动作前原状态**：执行前（`00-appops-install-unknown-original.txt`）记录了 `appops get ... REQUEST_INSTALL_PACKAGES` 原值（allow/deny/default）；仅当本脚本改动过（`InstallPermissionTouched`）时用 `appops set ... <原值>` 还原并回读校验，保存 `98-appops-restored.txt`、`23-appops-install-unknown-final.txt`；原始状态为关闭（常规情况）则收尾仍为关闭。若还原失败明确记 FAIL/退出码非零。
   ```bash
   adb -s PQY0221128016894 shell appops get cn.easyssh.app REQUEST_INSTALL_PACKAGES     # 执行前记录
   adb -s PQY0221128016894 shell appops set cn.easyssh.app REQUEST_INSTALL_PACKAGES <原值>  # 仅 touched 时
   ```
4. **核对 reverse 为空**：`adb -s PQY0221128016894 reverse --list` 应为空（保存 `24-adb-reverse-list.txt`）；若不为空：**不执行 `--remove-all`**，记录原始输出并报 FAIL/人工确认。
5. **最终核对**：`dumpsys package` 为 5.4.1/5040100（`25-final-version.txt`）；截图 `25-final-home.png`；logcat `99-final-logcat.txt`。
6. **释放通道**：`coord_release` 释放 CH-A，并在台账/inbox 追加释放行与结果摘要（成功/失败/恢复状态/证据路径/是否保留 APP）。
7. **证据目录**：`EasySSH/docs/it-v535b/ota-cha-puremode-retest/`（脚本默认；包含 `run.log`、各步骤 PNG/XML、dumpsys/appops/logcat 文本、`99-fail-reason.txt` 若失败）。证据保留，不删除。

## 五、失败 / 中断处理（每步失败即停）

- 任一断言失败、超时、出现账号/密码/登录/验证码、UI 找不到目标文本/开关：**立即停止，不改更多设置，不猜路径/不试密码**。
- 若曾把纯净模式增强防护关闭：按实际 UI 路径尝试恢复 ON（原状态 ON 时），保存恢复截图/XML 与结果文件（`98-puremode-restore-result.txt`：`PUREMODE_RESTORE=PASS` 或 `FAIL`+需人工恢复）；切换动作前已置 touched 标志，因此任何异常/finally 都会尝试恢复。
- 若曾开启“安装未知应用”：恢复为执行前记录的原状态（`appops set ... <原值>` 并回读校验）；失败明确记录。
- 清理动作（catch/finally 尽力执行）：`am force-stop cn.easyssh.app` → `pm clear cn.easyssh.app` → `KEYCODE_HOME`（不卸载 APP；保证失败也不会把 APP 留在运行/设置页）；随后保存最终证据。
- 保存现场证据：失败截图 `99-fail-screen.png`、失败原因 `99-fail-reason.txt`、logcat `99-fail-logcat.txt` / `99-final-logcat.txt`（脚本自动）。
- **不卸载 APP**；不继续安装/不重试多轮（除非 LB 再次批准）；保留 5.4.0/当前包现场与证据；回报 lead。
- 若是“系统安装器仍无继续安装/需账号” → 视为设备环境仍阻断，不再尝试绕过账号/系统；恢复纯净模式并回报，结论仍为未完成。

## 六、脚本说明（`tools/ota-cha-puremode-retest.ps1`）

- 兼容 Windows PowerShell 5.1；含中文，**UTF-8 带 BOM**（已回读 `EF BB BF`）；已做 `Parser::ParseFile` 静态语法检查（`parseErrors=0`；本轮未运行脚本、未连设备）。
- 参数：
  - `-Serial` 默认且**强制固定 `PQY0221128016894`**，传其它值脚本在最前面直接失败（exit 1，不执行任何 adb 命令）；所有 adb 调用只用该 serial；
  - `-AdbExe` 默认 `adb`；
  - `-Execute`（默认关闭；不加即只读预检 + 打印步骤）；
  - `-ApprovedByLB` + `-ApprovalRef <LB批准记录>`（`-Execute` 必填；缺失直接 BLOCKED）；
  - `-EvidenceDir` 默认 `docs\it-v535b\ota-cha-puremode-retest`；
  - `-WaitSec` 默认 2。
- `-Execute` 二次确认：交互提示输入固定确认短语 `CONFIRM-OTA-PUREMODE-RETEST`，使用大小写敏感比较（`-cne`），不一致/空即中止（exit 3）；不提供跳过二次确认的开关。
- 安全行为：默认模式只运行只读预检（`adb devices -l`/`get-state`/`dumpsys`/基线文件哈希/reverse/appops get 检查）并打印步骤；**不发送任何修改设备/系统的命令**（不 tap/不安装/不设置/不清数据）。
- 不硬编码任何账号/密码/口令；所有 UI 操作先 `uiautomator dump`，开关必须与标签同垂直区域唯一绑定，按钮必须精确文本且自身/祖先可点击；没有路径猜测；遇到密码输入框/明确账号登录文案/华为账号登录包抛 STOP（不对普通菜单词误停）。
- 证据安全：`Save-UiDump`/`Save-Screenshot` 保存前先删旧本地文件并检查 dump/pull 退出码（失败即报错，不复用陈旧 XML）；`-Execute` 开始清理证据目录旧 `*.xml`。
- 执行中每步（点击前、等待循环、下载/安装轮询）复查锁屏/息屏；锁屏即 STOP 并在 finally 尝试恢复纯净模式。
- 不卸载 APP（基线用 `adb install -r -d`；失败即停）；不执行 `adb reverse --remove-all`。

**本轮执行结果：未运行脚本（含默认预检均未执行，避免连设备）；仅静态 Parser 检查与 BOM 回读。**

## 七、本轮未做项

- 未运行 `tools/ota-cha-puremode-retest.ps1`（包括默认只读预检）；未执行 `adb` 任何命令、未连接/唤醒/解锁设备。
- 未修改纯净模式、未知来源权限或任何系统设置；未安装/卸载/清数据 APP；未上传/发布/改线上；未构建。
- 未取得新的真机证据；一切真机结论待 LB 批准后按本方案执行并留证。

## 八、第 4 轮复审 P1 修复记录（2026-12-20；仅改脚本/文档，未运行、未连设备）

- **P1-1 Beta 开关唯一识别**：`Find-LabeledSwitch` 先找唯一标签节点（About 页 `^Beta 渠道$`，限定 `package=cn.easyssh.app`），取标签 bounds 后在同一垂直区域（上下 14px 容差）找 `checkable=true/Switch/ToggleButton/CheckBox`，按可点击目标 bounds 归并；必须唯一一组，否则 STOP；`Set-BetaOn` 记录操作前后 `checked`（`12-beta-before.txt`/`12-beta-after.txt`），点击后确认变为 true。
- **P1-2 下载后系统安装器自动拉起**：不再只等 About 文本；等待循环识别三选一：About 页可点击“安装”按钮 + 下载完成文本 / 权限页（去授权、允许来自此来源的应用等）/ 系统安装器或权限控制器前台（`packageinstaller|installer|permissioncontroller|settings`）；任一出现即进入 `Invoke-InstallerFlow`。
- **P1-3 按钮点击范围**：新增 `Find-ClickableButtonsByText`（文本精确匹配、自身或祖先可点击、按 bounds 去重）；所有按钮 pattern 精确锚定（`^安装$`/`^继续安装$`/`^下载并安装$`/`^检查更新$`/`^去授权$` 等），排除“安装包已下载…”“安装来源…”等非按钮文本；多个匹配即 STOP；`Tap-Node` 拒绝不可点击节点（自动点到可点击祖先）。
- **P1-4 纯净模式恢复标志**：`Set-PureModeState` 在发出点击前即置 `PureModeTouched=true`；主流程在原状态 ON 时先记录 `PureModeOriginal=true`；任何异常/finally 调用 `Restore-PureModeIfNeeded`，恢复时保存截图+XML 与 `98-puremode-restore-result.txt`；失败明确 `PUREMODE_RESTORE=FAIL` 并置退出码 2/提示人工恢复。
- **P1-5 serial 固定**：脚本顶部断言 `$Serial -eq 'PQY0221128016894'`，不等于直接 exit 1（不执行任何 adb）；预检与全部操作只用该固定 serial。
- **P1-6 开关与标签绑定**：`Find-LabeledSwitch` 不再全局取第一个 Switch；必须由标签 bounds 同行/同垂直区域绑定唯一控件；`Find-PureModeUi` 要求点击后页面存在“纯净模式/增强防护”文本并成功绑定开关，否则 STOP。
- **P1-7 每步复查锁屏**：`Assert-Unlocked` 在预检、Execute 开始、`Tap-Node` 每次点击前、导航/按钮等待、下载等待、安装器轮询、收尾等调用；锁屏/息屏即 STOP，并走恢复流程（锁屏下恢复失败会明确记录需人工恢复）。
- **P2 一并修复**：`Assert-NoAuthPrompt` 仅匹配密码输入框、明确账号/密码/验证码文案、华为账号登录包；`Save-UiDump`/`Save-Screenshot` 先删旧本地文件并检查 `uiautomator dump`/`adb pull`/`screencap` 退出码；执行开始清理旧 `*.xml`；`appops get` 记录“安装未知应用”原状态、只在 touched 时恢复原值并回读；finally 统一做收尾（恢复权限/纯净模式 + force-stop/pm clear/HOME + reverse 检查）；二次确认改 `-cne`；恢复后额外保存 XML。
- **静态检查（本轮实际执行，未运行脚本）**：PowerShell 5.1.19041.7940 `Parser::ParseFile` → `PARSE-OK ota-cha-puremode-retest.ps1 tokens=6324`，`parseErrors=0`，`PARSE_EXIT=0`；BOM 回读 `first3=EF BB BF`（48077 字节）。
