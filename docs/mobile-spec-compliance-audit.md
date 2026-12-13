# EasySSH 手机版 · 设计方案逐条符合性核对（2026-12-11）

> 核对对象：`docs/mobile-ui-design.md`（v1 提案，432 行，2026-12-10 02:43）
> 核对基线：`harmony/`（ArkTS，21 页 + 6 终端子组件）、`android/`（Compose，12 页 + 4 bridge）、`crates/easyssh-ohos` + `crates/easyssh-android`（双桥）、`docs/mobile-regression-result.md`（CH-A/CH-B 真机回归）、`scripts/`（i18n 校验/OTA 发布）
> 判定口径：**✅ 符合**（方案要求已落地且有代码/真机证据）｜**⚠️ 部分符合**（主体有了，子项缺或语义减弱）｜**❌ 未实现**（方案明确要求但代码中无实现，含空桩/TODO）｜**🚫 偏离**（实现与方案文字冲突，需拍板）
> 统计：逐条核对 **78** 项 → ✅ **47** ／ ⚠️ **11** ／ ❌ **16** ／ 🚫 **4**
>
> **2026-12-11 更新**：C-01～C-04 四项冲突、两个工程机制缺口、两个小偏差已全部修复并编译验证，
> 详见文末「六、修复记录（2026-12-11）」。本文表格保留核对当时的原始判定作为基线。

---

## 一、总体结论

1. **骨架与视觉层几乎 1:1 落地**：4 Tab 导航、12 个页面、双主题分档主色（逐色值一致）、触控/圆角/卡片/六色标签/动效 tokens、终端页全套交互（辅助键条两页粘滞、5 种手势、会话抽屉、查找、9 项溢出菜单、状态语言、重连黄条）双端齐备。
2. **安全与通道层达标**：启动锁（生物识别优先 + PIN + 3 次失败冷却）、known_hosts 首连采集、三认证、网关 600s JWT + WSS 隧道双模、WebDAV `.esshbak` 同格式推送/拉取、双端自建 OTA（Ed25519 验签 + SHA256）。
3. **主要缺口集中在“手机专属增强”和“执行面”**：扫码接力、通知栏会话状态、桌面快连、分屏、命令面板、伪本地化全部未做；端口转发只有开关没有隧道、宏只有编辑器没有执行器、SFTP 无 ⇄ 对传/进度/断点续传。
4. **有 4 处实现与方案文字直接冲突**，需 YG 拍板（见第五节），其中「单文件 16MB 上限 vs M2 验收 100MB 断点续传」是硬冲突。
5. **架构层“一套共享 core”只兑现了一部分**：`easyssh-core`（信封加密/OTA 签名）确实双端共用，但 **SSH/SFTP/PPK/knock/tunnel 在 `crates/easyssh-ohos` 与 `crates/easyssh-android` 各写一份**（46KB `ssh.rs` + 40KB `ppk.rs` + 18KB `tunnel.rs` 平行复制），与 §8 架构图“共享层（Rust）”的意图有差距，双份维护风险需评估。

---

## 二、逐条核对表

### §0 结论速览（9 条决策）

| # | 方案条目 | 要求 | 状态 | 证据 / 缺口 |
|---|---|---|---|---|
| 0.1 | 导航骨架 | 底部 4 Tab（主机/传输/工具/我的）+ 连接后全屏终端压 Tab 之上 | ✅ | `harmony/.../pages/Index.ets:1-8`（TabNav + router 栈）；`android/.../ui/EasySSHNav.kt:291-352`（MainTabsScreen + 独立终端路由 :149） |
| 0.2 | 终端渲染 | WebView + xterm.js，与 Windows 同一份资产 | ✅ | `android/app/src/main/assets/terminal/{xterm.js 289KB, addon-fit, addon-search}`；`harmony/.../resources/rawfile/terminal/*` |
| 0.3 | 多会话 | 竖屏滑动切换 + 顶部会话抽屉；平板/折叠/横屏**解锁分屏** | ⚠️ | 滑动切换：`android/.../TerminalScreen.kt:161`（会话 pager）；抽屉：`harmony/.../terminal/SessionDrawer.ets`、`TerminalScreen.kt:548`；**分屏未实现**（无 600/840 断点，`module.json5` 已声明 tablet/2in1） |
| 0.4 | 主题 | 暗 `#10B981` / 浅 `#059669` 分档，终端恒深底 | ✅ | `harmony/.../common/Theme.ets:37-70`；`android/.../ui/Theme.kt:27-58`（逐值一致） |
| 0.5 | 双端架构 | 共享 Rust core；鸿蒙 NAPI、安卓 UniFFI；UI 各自原生 | ⚠️ | NAPI：`crates/easyssh-ohos/src/lib.rs`；UniFFI：`crates/easyssh-android/src/lib.rs` + `android/.../uniffi/easyssh_android/easyssh_android.kt`（100KB 生成物）+ 三 ABI so；**仅 easyssh-core 共享，SSH 栈双份**（见 §8 行） |
| 0.6 | 多语言 | 四语对齐、切换即生效不重启 | ⚠️ | 鸿蒙 ✅（`common/i18n.ets` ZH/TW/EN/KO 全量 + `Index.ets:87-90` langRev 重建）；**安卓 ✗**（`DataStoreSettings.kt:163` 只落库，无 locale apply） |
| 0.7 | 手机专属 6 项 | 辅助键盘条/手势/生物识别/扫码接力/通知栏/桌面快连 | ⚠️ | 前 3 项 ✅（`terminal/ExtraKeys.ets`、`TerminalScreen.kt:429-487`、`Lock.ets`）；**扫码、通知栏、快连全 ✗** |
| 0.8 | 分期 | M1→M6 六期 | ⚠️ | 见 §9 行 |

### §1.2 目标（4 条）

| # | 方案条目 | 状态 | 说明 |
|---|---|---|---|
| 1.2.1 | 功能对齐 Windows、按手机重设形态 | ⚠️ | 12 页骨架对齐；执行面 6 项缺（转发隧道/宏执行/对传/断点/反馈/归属地） |
| 1.2.2 | 品牌视觉一致（Emerald 色阶 + 双主题分档） | ✅ | 双端 Theme 逐值一致；品牌图标同源（`docs/mobile-regression-result.md:19` it-rl-lockon.png） |
| 1.2.3 | 手机端独有连接/运维体验 | ⚠️ | 辅助键条/手势/生物识别已做；扫码/通知/快连未做 |
| 1.2.4 | 一套 tokens 驱动 ArkTS + Compose，构建期生成 | ❌ | `Theme.ets`/`Theme.kt` **两份手写常量**，`scripts/` 无生成器（仅 `prepare-release.ps1` 提及 design-tokens，`ui/design-tokens.css` 为桌面端资产） |

### §2 功能映射（18 行）

| # | 功能域 | 手机形态要求 | 状态 | 证据 / 缺口 |
|---|---|---|---|---|
| 2.1 | 会话列表 | 首页卡片 + 长按动作面板 + 分组胶囊 | ✅ | `HostList.ets:545,680`；`HostListScreen.kt:208-260,290` |
| 2.2 | 新建/编辑连接 | 全屏表单分步折叠、同字段 | ⚠️ | 四折叠 + 三认证 ✅（`HostEdit.ets:1-6`、`HostEditScreen.kt:79`）；**私钥“文件导入/扫码”双端空桩**（`HostEditScreen.kt:411,432`；鸿蒙仅粘贴） |
| 2.3 | 多标签终端 | 抽屉 + 左右滑；平板/横屏解锁分屏 | ⚠️ | 抽屉/滑动 ✅；分屏 ✗ |
| 2.4 | SFTP | 本地⇄远程上下双面板 + 队列 Tab | ⚠️ | 双面板 ✅（`SftpBrowse.ets:1-7`、`SftpBrowseScreen.kt:198-215`）；**⇄ 一键对传仅出现在注释**（`SftpBrowseScreen.kt:64`） |
| 2.5 | 端口转发 | 工具 Tab 卡片列表，每条启停开关 | ⚠️ | 列表 + 开关 ✅（`Tools.ets:563-650`、`ToolsScreen.kt:161-300`）；**开=仅持久化开关态，无隧道**（`Tools.ets:636 TODO(NAPI-GAP forward-tunnel)`；Rust 双 crate 无 forward 导出） |
| 2.6 | 快捷命令 | 终端 chips 行 + 工具页管理 | ✅ | `terminal/QuickChips.ets`、`TerminalScreen.kt:381-420`（默认前 5 条）；管理页：`Tools.ets:980`、`ToolsScreen.kt:804`。**鸿蒙 chips 不截前 5 条**（`QuickChips.ets:59` 全量渲染）→ 小偏差 |
| 2.7 | 宏序列 | 工具列表 + 终端页一键执行（步骤高亮 + 危险确认） | ⚠️ | 编辑器 ✅（`Tools.ets:760-980` 发送/等待/确认三型）；**终端页无宏执行入口**（`TerminalPage.ets` 无 macro 引用） |
| 2.8 | 广播 | 终端页右上广播图标（多选会话） | ⚠️ | 安卓 ✅ 真实现（`TerminalWebBridge.kt:198-258` 多会话 fan-out）；**鸿蒙仅状态位**（`TerminalPage.ets:1979-1986` 单会话提示，无多会话并存架构） |
| 2.9 | 终端查找 | 顶栏搜索图标 → 查找条 | ✅ | `terminal/FindBar.ets`、`TerminalScreen.kt:487-512` |
| 2.10 | 敲门 SPA | 工具卡片一键敲门→连；会话绑定自动敲门 | ⚠️ | 一键敲门 ✅（`Tools.ets:210,674`；`ToolsScreen.kt:335-430`；fko 已静态编入双 so）；**敲门成功后不自动发起连接**、会话“连接前动作”未接线 |
| 2.11 | 网关 | 我的 → 网关页 + 表单内直连/网关切换 | ✅ | `Me.ets:1587`；`MeScreen.kt:472`；`GatewayBridge.ets`、`crates/easyssh-android/src/tunnel.rs` |
| 2.12 | 主密码 | 启动锁：生物识别优先 + PIN 后备（**底层同一主密码**） | 🚫 | 锁链完整 ✅（`Lock.ets:1-9`、`LockScreen.kt:55-120`）；但为**独立 6 位 PIN + 本地 verifier**，未与桌面主密码同源派生（方案“同一口令派生”未兑现） |
| 2.13 | 备份同步 | 同一 WebDAV 通道双向同步，与 Windows 共库 | ⚠️ | 推送/拉取/合并 ✅（`Me.ets:506-811`；`MeScreen.kt:566-761`；MAGIC ESSHBAK1，敏感字段不出库——`mobile-regression-result.md:13-16`）；**合并策略为“已有不覆盖”**，非方案要求的 mtime+设备名冲突提示 |
| 2.14 | 升级 | 我的 → 关于 → 检查更新（双端自建 OTA 同签名校验） | ✅ | `Me.ets:879-1001`（otaCheck 验签 + 进度 TSFN + hdc 指引）；`MeScreen.kt:1087-1400` + `bridge/OtaInstaller.kt`；`scripts/{harmony,android}-ota-publish.ps1`。注：鸿蒙 `OTA_MANIFEST_DEFAULT` 仍是 `https://ota.example.com/...` 占位（`Me.ets:37`） |
| 2.15 | 反馈/日志 | 我的 → 反馈（系统相册选图） | ❌ | 双端 TODO：`Me.ets:2130 // TODO(NAPI-GAP feedback)`；安卓无反馈页 |
| 2.16 | i18n | 四语全量对齐、切换即生效 | ⚠️ | 见 0.6 |

### §3 设计原则（6 条）

| # | 原则 | 状态 | 证据 |
|---|---|---|---|
| 3.1 | 终端优先（一键直达/全屏沉浸） | ✅ | 全屏路由压栈；`TerminalPage.ets` 3261 行全套交互 |
| 3.2 | 拇指热区（≥44vp、主按钮 48vp） | ✅ | `Theme.ets:75-80`（44/48/56）；`Theme.kt:144-158`（44/48/56/48 动作项） |
| 3.3 | 桌面功能不阉割式平移 | ⚠️ | 6 项功能转成“只有 UI 没有执行”（转发/宏执行/对传/断点/反馈/归属地） |
| 3.4 | 单手可达、危险操作二次确认 | ✅ | 删除会话红字确认（`HostList.ets:721`）；断开/取消重连确认条 |
| 3.5 | 暗色默认、浅色完整、终端恒深底 | ✅ | `Theme.ets:45-51,70`；真机浅色核验 `mobile-regression-result.md:18` |
| 3.6 | 状态永远可见（统一徽章语言） | ✅ | `●◐○▲`（`HostList.ets:49`、`TerminalPage.ets:1442`）；传输态徽章 `TransferQueueScreen.kt:181-184` |

### §4 信息架构

| # | 条目 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 4.1 | 4 Tab 常驻 + 模态层 + 未连接引导 | ✅ | Tab ✅；未连接进传输提示 `mobile.sftp.toastNeedSession`（`SftpBrowse.ets:316`）；工具允许离线配置 |
| 4.2 | 页面清单 12 页（HostList/HostEdit/Terminal/SftpBrowse/TransferQueue/Tools×6/Me×6/Lock） | ✅ | 全部存在：`harmony/.../pages/*`（HostList/HostEdit/TerminalPage/SftpBrowse/TransferQueue/Tools/Me/Lock）；`android/.../ui/pages/*`（同构 8 页 + ToolsScreen 内 6 子页 + MeScreen 内 6 子页） |

### §5 视觉规范

| # | 条目 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 5.1 | 继承 Windows tokens（brand 50–900、Slate、间距、圆角、动效同源） | ⚠️ | 语义色/间距/圆角/动效同源 ✅；**brand-50…900 全阶未落 token**（只落语义档），桌面 `ui/design-tokens.css` 未参与移动端构建 |
| 5.2 | accent/strong/text/focus-ring/success/warning/danger/info/背景/文字/终端底 12 组逐值 | ✅ | `Theme.ets:37-70` vs `Theme.kt:27-58` 与方案 §5.2 表格完全一致（含 focus-ring ARGB 换算注释 `Theme.ets:15-16`） |
| 5.3 | 触控 44vp / 主按钮 48vp / Tab 56vp+安全区 | ✅ | `Theme.ets:75-77`；`Index.ets` bottomInset 读取（`Index.ets:106-121`）；`EasySSHNav.kt:302-306` |
| 5.3 | 圆角 12/10/999、卡片 ≥64vp + 3vp 色条、六色标签盘、字体回退链、动效 120/200/320 + cubic-bezier | ✅（动效）/ ⚠️（字体） | 圆角 `Theme.ets:78-80`；六色盘 `HostEdit.ets:334`（`AppTheme.tagColors()`）、`HostEditScreen.kt:335`（`LabelPalette`）；动效 `Theme.ets:89-92`、`Theme.kt:161-164`；**字体回退链（Noto Sans KR 等）未见显式声明** |
| 5.4.1 | 词典同源（`ui/assets/i18n-dict.js` 构建期抽取生成 ArkTS / strings.xml ×4） | ❌ | 双端词典为**手写**（`harmony/.../common/i18n.ets` 120KB；`android/.../res/values*/strings.xml` ×4 手写）；`scripts/` 只有 **parity 校验**（`check-i18n-parity.ps1` / `check-i18n-parity-android.ps1`），**无生成器** |
| 5.4.2 | 切换立即生效不重启 | ⚠️ | 鸿蒙 ✅（`Index.ets:87-90` + `Me.ets` setLang）；安卓 ✗（`DataStoreSettings.kt:163` 仅落库；F-04 记录 API31 限制） |
| 5.4.3 | 首次跟随系统语言；非四语回落 **zh-CN** | 🚫 | 鸿蒙 `i18n.ets:1341-1351` 跟随系统 ✅，但**未知语言回退 `en`**（注释 `i18n.ets:5` 明示），与方案“回落 zh-CN”冲突；安卓靠资源目录回落（默认 `values/`=简中），符合方案但 zh-HK/MO 不归一 zh-TW |
| 5.4.3.5 | 数字/尺寸走 `tf()`；符号优先界面不译 | ✅ | `t/tf` 双函数（`i18n.ets`）；辅助键条符号不译（`ExtraKeys.ets`）；皮肤英文名不译（`TerminalPage.ets:97`） |
| 5.5 组件规则 | Tab 单行 10sp ellipsis / 按钮弹性 / 对话框堆叠 / 胶囊内容撑开 / 卡片三行独立 / 动作面板 48vp / Toast 2 行 / 设置行右对齐固定 | ✅（9/10） | Tab `ETextTabLabel`；胶囊 `HostListScreen.kt:155`；卡片 `HostListScreen.kt:290`；动作面板 `HostList.ets:545`（≥48vp、图标 24vp）；设置行 `Me.ets:1233`。**对话框按钮超宽自动纵堆**未见显式实现 |
| 5.5.1 | 构建期长度审计 + en/ko>zh×1.8 高风险清单 | ✅ | `scripts/_len-audit.mjs`（6.3KB）；`docs/i18n-risk-list.md`（31KB） |
| 5.5.2 | 伪本地化测试（1.6x + 方括号，CI 截图 Fail） | ❌ | 全仓无伪语言包/伪本地化脚本（`pseudo|qps` 搜索 0 命中） |
| 5.5.3 | 四语真机走查归档 `docs/i18n-screens-mobile/` | ❌ | 仅有桌面端 `docs/i18n-screens/`（5 张 jpg）；手机四语截图散在 `docs/it-*.png`，无归档目录、无四语矩阵 |
| 5.5.4 | 组件层统一 EText，禁止裸 Text 无 maxLines | ⚠️ | `EText.ets` / `EText.kt` 存在；鸿蒙已把 **39 处动态 EText 改原生 Text 并保留 maxLines**（`mobile-regression-result.md:88-96`）；**安卓仍有裸 `Text(` 调用**，无 Lint/校验门禁 |

### §6 页面详细设计

**6.1 主机列表**

| # | 条目 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 6.1.1 | 顶栏：搜索 / 扫码 / 新建 | ⚠️ | 搜索 + 新建 ✅；**扫码空桩**（`HostList.ets:564 "扫码接力按里程碑后接入"`；`EasySSHNav.kt:337 onScanImport = { /* 接线 */ }`） |
| 6.1.2 | 分组胶囊横滚（同 Windows 分组） | ✅ | `HostList.ets:621`、`HostListScreen.kt:155-175`（内容撑开宽度） |
| 6.1.3 | 卡片：色条/三行/延迟徽章/状态点，延迟可关 | ✅ | `HostList.ets:475-524`（tnum 等宽数字）；`HostListScreen.kt:352-366`；开关 `HostListScreen.kt:103` |
| 6.1.4 | 长按动作面板：连接·克隆·编辑·归属地·删除 | ⚠️ | 五项齐 ✅（`HostList.ets:680-720`、`HostListScreen.kt:208-260`）；**归属地为桩**（`PersistentStores.kt:252` 返回 null；`EasySSHNav.kt:338 onQueryLocation = { /* 接线 */ }`） |
| 6.1.5 | 下拉刷新 = 批量测活（默认关） | ❌ | 双端均无下拉刷新（鸿蒙 `HostList.ets` 无 onRefresh；安卓同） |
| 6.1.6 | 搜索主机/名称/备注模糊匹配 | ✅ | `HostList.ets`/`HostListViewModel.kt` 三字段过滤 |

**6.2 新建/编辑连接**

| # | 条目 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 6.2.1 | 四折叠分组（基础/认证/高级/网关） | ✅ | `HostEdit.ets:1-6`；`HostEditScreen.kt:79,122` |
| 6.2.2 | 三认证 + 口令明文切换 | ✅ | `HostEdit.ets:383-401`；`HostEditScreen.kt:394-399` |
| 6.2.3 | 私钥：文件导入/粘贴/扫码 | ❌ | 仅粘贴 ✅；**文件导入空桩**（`HostEditScreen.kt:411 "文件导入：core 接线 SAF"`、`:432 PPK 文件导入`）；扫码 ✗ |
| 6.2.4 | 高级：自动敲门/编码/启动命令/keepalive | ✅ | `HostEdit.ets:462-478`（utf8/gbk）；`HostEditScreen.kt:469-481`（含 5 种编码） |
| 6.2.5 | 底部固定：测试连接 + 保存 | ✅ | `HostEdit.ets:574`、`HostEditScreen.kt:192` |
| 6.2.6 | known_hosts 首连指纹确认弹层（SHA256 + 接受/拒绝） | ✅ | `HostEdit.ets:118-128,580`；`HostEditScreen.kt:562-592` |

**6.3 终端页**

| # | 条目 | 状态 | 证据 |
|---|---|---|---|
| 6.3.1 | 顶栏：返回·会话▾·名称·状态·广播·查找·⋮ | ✅ | `TerminalPage.ets:2791`；`TerminalScreen.kt:208-260` |
| 6.3.2 | 会话切换抽屉（名称/主机/延迟/状态 + 新建位） | ✅ | `terminal/SessionDrawer.ets`；`TerminalPage.ets:2927`；`TerminalScreen.kt:548-613` |
| 6.3.3 | 辅助键条：固定可锁定、Shift 高亮、Ctrl 粘滞、两页（含 F1-F12） | ✅ | `terminal/ExtraKeys.ets`（9.5KB）；`TerminalScreen.kt:429-487,730`（两页 pager + 粘滞高亮） |
| 6.3.4 | 快捷命令 chips（可开合、▸ 管理、横滚） | ✅ | `QuickChips.ets`；`TerminalScreen.kt:381-420,524` |
| 6.3.5 | 输入框模式（Termius 式，可选） | ✅ | `terminal/InputBar.ets`；`TerminalScreen.kt:444`（E10） |
| 6.3.6 | 菜单 9 项（断开/重连/复制模式/清屏/字号/皮肤/SFTP/导出/输入模式） | ✅ | `TerminalPage.ets:2958-3000`；安卓同源 |
| 6.3.7 | 手势 5 种（左右滑/捏合/长按复制/下滑收键盘/下拉抽屉） | ✅ | `TerminalPage.ets:2099-2160`；`TerminalScreen.kt:340-365`（捏合 zoom） |
| 6.3.8 | 状态语言 ●◐○▲ + 重连 1/2/4/8/16s 上限 30s×5 + 黄条倒计时可取消 | ✅ | `TerminalPage.ets:57-59,832-911,2845`；真机证据 `mobile-regression-result.md:68` |

**6.4 传输（SFTP）**

| # | 条目 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 6.4.1 | 上下双面板（本地在上/远程在下） | ✅ | `SftpBrowse.ets:1-7`；`SftpBrowseScreen.kt:198-215` |
| 6.4.2 | `⇄` 一键对传选中项 | ❌ | 仅出现在文件头注释（`SftpBrowseScreen.kt:64`），无实现 |
| 6.4.3 | 长按：下载/上传/重命名/删除/新建目录/属性/整目录下载 | ✅ | `SftpBrowse.ets:386-447`（真实 NAPI：rename/remove/mkdir/downloadDir）；`SftpBrowseScreen.kt:290-472`（含 sftpStat 属性） |
| 6.4.4 | 队列页：暂停/恢复/取消 | ⚠️ | 状态机 + 按钮 ✅（`TransferQueue.ets:1-16`；`TransferQueueScreen.kt:74-184`）；**运行中取消 = 完成后丢弃并删半成品**（无真暂停），因 Rust 无进度/暂停原语 |
| 6.4.5 | 通知栏常驻进度（E5） | ❌ | 安卓仅声明权限无 service（`AndroidManifest.xml:8,10`，全仓无 Notification/BuildChannel）；鸿蒙 `module.json5` 仅 INTERNET |
| 6.4.6 | 断点续传 + 切后台继续（前台服务） | ❌ | 无 resume 原语；单文件硬上限 16MB（`crates/easyssh-android/src/ssh.rs:41`、`SftpBrowse.ets:33`） |
| 6.4.7 | 传输进度条真实百分比/速度 | ⚠️ | 有进度条与速度回填，但运行中为不确定样式（`TransferQueue.ets:9-14`） |

**6.5 工具（6 卡）**

| # | 卡片 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 6.5.1 | 端口转发 | ⚠️ | 见 2.5 |
| 6.5.2 | SPA 敲门（一键→直达连接、会话绑定） | ⚠️ | 见 2.10 |
| 6.5.3 | 宏序列（步骤高亮、危险确认、终端执行） | ⚠️ | 见 2.7 |
| 6.5.4 | 快捷命令管理（排序/图标/会话范围） | ✅ | `Tools.ets:980-1070`；`ToolsScreen.kt:804-900`（上移/删除/范围） |
| 6.5.5 | 批量广播 | ⚠️ | 见 2.8 |
| 6.5.6 | 延迟监控（条形图、可开关、默认关） | ✅ | `Tools.ets:1164-1260`；`ToolsScreen.kt:1012-1050`；决策 §10.5 已按“默认关”落地 |

**6.6 我的（设置）**

| # | 区块 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 6.6.1 | 安全：启动锁 / 密钥管理（生成·导入·诊断）/ known_hosts 列表 | ⚠️ | 锁 ✅；known_hosts ✅（`Me.ets:248`、`MeScreen.kt:432-456`）；密钥**生成 ✅ / 导入 ✅ / 诊断 ✗**（`Me.ets:6` 注释“诊断 TODO”；`MeScreen.kt:226` 仅 keygen） |
| 6.6.2 | 连接：网关 / SPA 默认参数 / 备份同步 | ✅ | `Me.ets:1587,1876(语言),1714(同步)`；`MeScreen.kt:472,566` |
| 6.6.3 | 外观：主题暗浅 + 5 套皮肤 + 字号 | ✅ | `Me.ets:1784`（皮肤五选同 Windows）；`TerminalPage.ets:3068`；`MeScreen.kt:907` |
| 6.6.4 | 语言页 | ✅（修复后） | 真机修复 `mobile-regression-result.md:99-106`（F-06/07/08 全闭环） |
| 6.6.5 | 升级 / 反馈 / 关于 | ⚠️ | 升级 ✅ / 关于 ✅；**反馈 ✗** |

**6.7 全局组件**

| # | 条目 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 6.7.1 | 命令面板（会话/快捷命令/设置项统一搜索） | ❌ | 双端无 palette（`命令面板|palette|CommandPalette` 0 命中） |
| 6.7.2 | 启动锁（冷启/回前台超时、生物识别优先、失败 3 次转 PIN） | ✅ | `Lock.ets:1-9,123-135`；`LockScreen.kt:94-120`；回前台重锁 `Index.ets:60-100`（AppStorage `lock.relock`） |
| 6.7.3 | 统一 Toast/对话框、危险操作红字 | ✅ | `Me.ets` showToast；危险红字 `TerminalPage.ets:2966`、`SftpBrowse.ets` |

### §7 手机端专属增强（E1–E14）

| # | 功能 | 优先级 | 状态 | 证据 / 缺口 |
|---|---|---|---|---|
| E1 | 辅助键盘条 | P0 | ✅ | `ExtraKeys.ets`；`TerminalScreen.kt:429` |
| E2 | 手势操作 | P0 | ✅ | 见 6.3.7 |
| E3 | 生物识别启动锁 | P0 | ✅ | 见 6.7.2（PIN 体系与桌面主密码非同源，见 2.12 🚫） |
| E4 | WebDAV 双向同步 | P0 | ⚠️ | 见 2.13（功能通、合并语义弱） |
| E5 | 通知栏会话状态 | P0 | ❌ | 见 6.4.5 |
| E6 | 扫码接力 | P0 | ❌ | 见 6.1.1 / 2.2.3（Windows 端出码已具备：`mobile-regression-checklist.md:41-43`，手机端导入 UI 明确记为缺口） |
| E7 | 一键敲门+连接 | P1 | ⚠️ | 见 2.10 |
| E8 | 延迟徽章 | P1 | ✅ | 见 6.1.3 |
| E9 | 桌面快连（长按图标/小组件最近 4 会话） | P1 | ❌ | 无 `shortcuts.xml`/widget 资源（安卓 res 仅 `xml/file_paths.xml`；鸿蒙 `module.json5` 无 shortcuts） |
| E10 | 输入框模式 | P1 | ✅ | 见 6.3.5 |
| E11 | 横屏沉浸 + 悬浮快捷键轮盘 | P1 | ⚠️ | 横屏断点/两列表单/SFTP 抽屉 ✅（`TerminalPage.ets:1040-1043,2733`）；**全屏沉浸与悬浮轮盘 ✗** |
| E12 | 折叠屏/平板分屏（≥600dp 上下、≥840dp 四宫格） | P2 | ❌ | 无 600/840 布局断点（仅 `ConfigPage.ets:60` 600vp 两列表单） |
| E13 | 手环级快连 | P2 | — | P2 可砍，未做属预期 |
| E14 | 会话输出分享成图 | P2 | ❌ | 仅导出为文本文件（`TerminalPage.ets:1853 export/*.log`），未做图片渲染分享 |

### §8 技术路线

| # | 条目 | 状态 | 证据 / 缺口 |
|---|---|---|---|
| 8.1 | 共享层：core·russh·russh-sftp·fwknop·spa·crypto·known_hosts·ppk·config·gateway-client | ⚠️ | `easyssh-core` 共享 ✅（两 crate 均 `path = "../easyssh-core"`）；**russh/russh-sftp/ppk/knock/tunnel 双份实现**（`crates/easyssh-android/src/{ssh.rs 46KB, ppk.rs 40KB, knock.rs 14KB, tunnel.rs 18KB}` vs `crates/easyssh-ohos/src/{lib.rs, ppk.rs, tunnel.rs}`） |
| 8.2 | 鸿蒙 NAPI / 安卓 UniFFI + 三 ABI + fko NDK 交叉编译 | ✅ | `uniffi/easyssh_android.kt` + `jniLibs/{arm64-v8a,armeabi-v7a,x86_64}/libeasyssh_android.so`；`crates/easyssh-android/Cargo.toml` build.rs 静态编 `vendor-libfko`；`build-rust.ps1` |
| 8.3 | 终端两端 WebView + xterm.js（含 search addon），16ms 合帧 | ✅ | `addon-search.js` 双端在；`TerminalPage.ets` 16ms 合帧 |
| 8.4 | 同步协议沿用 `cfg_webdav_*` 包格式（打包+签名） | ✅ | `.esshbak`/MAGIC ESSHBAK1 + 信封口令（`Me.ets:506-548`） |
| 8.5 | i18n 构建期抽取生成双端资源 + 四语 key 强校验 | ⚠️ | 强校验 ✅（`check-i18n-parity*.ps1`）；**抽取生成 ✗**（见 5.4.1） |
| 8.6 | OTA：安卓复用 ota_sign；鸿蒙按市场规范 | ✅ | `crates/*/src/ota*.rs`（Ed25519 + canon）；`scripts/*-ota-publish.ps1`；v5.3.2/5.3.3/5.3.4 已在线 |
| 8.7 | 构建产物 HAP + AAB/APK + CI 双端烟测 | ⚠️ | 产物齐（`entry-default-signed.hap` 10,308,331B@19:04；`app-release.apk` 20,301,703B@17:29）；**CI 双端烟测未见**（`verify-release.ps1` 仅桌面） |

### §9 里程碑验收

| 期 | 方案验收 | 状态 | 实况 |
|---|---|---|---|
| M1 | 真机连 3 类认证主机；双主题品牌色核对；四语 + 伪本地化走查 | ⚠️ | 真机四层根因修复 + 连接/回显 ✅（`mobile-regression-result.md:9-10`）；PPK v2/v3 与 OpenSSH 私钥**只有模拟器证据**（`真机验收清单-EasySSH.md:36`）；双主题 ✅；**伪本地化 ✗、四语矩阵归档 ✗** |
| M2 | 100MB 断点续传、目录对传 | 🚫 | 目录对传 ✅（sftpDownloadDir）；**100MB 断点续传不可能通过**：单文件硬上限 16MB（`ssh.rs:41`）且无 resume |
| M3 | 敲门→连接全链路、宏 5 步执行 | ❌ | 敲门仅到“敲门成功”提示；宏无终端执行入口 |
| M4 | Windows↔手机同步往返一致；扫码导入 <3s | ⚠️ | 同步往返 ✅（真机推送 2159B / 拉取合并语义正确）；**扫码 ✗** |
| M5 | Compose 全量复刻 + UniFFI + OTA | ⚠️ | 12 页 + UniFFI + OTA ✅；与鸿蒙存在功能差（安卓多真广播、少横屏适配） |
| M6 | 平板四宫格、无障碍扫描、i18n 四语走查 | ❌ | 分屏 ✗、a11y 未见专项、四语走查未归档 |

### §10 待确认决策点（方案自身留的 5 问）

| # | 决策点 | 实况 | 结论 |
|---|---|---|---|
| 10.1 | 首页卡片 vs 紧凑行 | 已实现卡片列表（可读性优先） | 已按“倾向卡片”落地 ✅ |
| 10.2 | 终端默认直写 xterm vs 默认输入框 | 默认直写 + 可切输入框（`TerminalPage.ets:2992`、`TerminalScreen.kt:444`） | 已按“倾向直写”落地 ✅ |
| 10.3 | 扫码接力是否纳入本期 | Windows 出码已做，手机导入未做 | **未纳入**（缺口 E6） |
| 10.4 | 安卓端排期 | 已与鸿蒙并行建成（M5 提前） | 已决 ✅ |
| 10.5 | 延迟监控默认开关 | 默认关（`HostListScreen.kt:103`、Tools 开关） | 已按“建议默认关”落地 ✅ |

---

## 三、缺口清单（按补齐优先级）

### P0（阻塞“手机版可用/可发布叙事”）

| # | 缺口 | 影响 | 建议路径 |
|---|---|---|---|
| G-01 | 端口转发无隧道执行（`Tools.ets:636`、安卓同） | 工具页 1/6 卡是“假开关”，与 Windows 基线不符 | Rust 双 crate 增 `forward_start/stop`（russh `direct-tcpip` + 本地 TcpListener），ArkTS/Kotlin 接开关；优先鸿蒙（NAPI 已有先例） |
| G-02 | 宏无执行器 | M3 验收不过 | 终端页加“宏 ▸”入口，按 SEND/WAIT/CONFIRM 三型逐步下发 + 高亮 + 危险步骤确认对话框 |
| G-03 | SFTP 无进度/暂停/取消原语 + 16MB 上限 | M2 验收不过、大文件不可用 | `crates/*/src/ssh.rs` 增 `sftp_transfer_start(TSFN 进度)/pause/resume/cancel`，上限改按可用内存/流式分块，支持 `.part` + offset 续传 |
| G-04 | 通知栏会话/传输状态（E5） | P0 项缺失 | 安卓：前台 Service + NotificationChannel（已声明权限）；鸿蒙：`requestPermissions` 加 `KEEP_BACKGROUND_RUNNING` + `notificationManager` 常驻通知 |
| G-05 | 扫码接力手机端导入（E6） | M4 验收不过 | 安卓 `zxing-android-embedded` / 鸿蒙 `@kit.ScanKit` 扫 Windows 出码 payload → 复用 HostEdit 写入链路；<3s 目标 |
| G-06 | 反馈通道（相册选图上传） | 我的页有入口无功能 | 复用站点 `/api/feedback/submit` + 附件上传（`site-server` 已有接口）；鸿蒙需 `photoAccessHelper` |

### P1（体验完整性）

| # | 缺口 | 建议路径 |
|---|---|---|
| G-07 | 命令面板（统一搜索） | 复刻桌面 palette：会话 + 快捷命令 + 设置项索引，顶栏下拉 |
| G-08 | 归属地查询桩 | 接 Rust `geo`（桌面 `src-tauri/src/geo.rs` 已有）+ 缓存 |
| G-09 | 私钥文件导入（双端空桩） | 安卓 SAF `OpenDocument`；鸿蒙 `DocumentViewPicker`，读文本进 `privateKey` |
| G-10 | 密钥“诊断” | 复用桌面 key 诊断逻辑（指纹/权限/配对检查） |
| G-11 | 桌面快连 E9 | 安卓 `shortcuts.xml`（最近 4 会话，静态+动态）；鸿蒙 `shortcuts` 配置 |
| G-12 | 下拉刷新批量测活 | 复用 `sshProbe`（鸿蒙）/`store.pingAll()`（安卓），默认关、开关记忆 |
| G-13 | SFTP `⇄` 一键对传 | 选中项双向入队，冲突提示 |
| G-14 | 鸿蒙广播多会话 | 需先解决“单 TerminalPage 单会话”架构（会话池化），否则广播无法真实生效 |

### P2（工程机制/打磨）

| # | 缺口 | 建议路径 |
|---|---|---|
| G-15 | i18n 双端词典抽取生成 | 写 `scripts/gen-i18n-mobile.mjs`：读 `ui/assets/i18n-dict.js` → 生成 `Theme`/`i18n.ets` 段 + `strings.xml`×4，接 CI，失败即 Fail |
| G-16 | tokens 单一事实源生成 | 同上模式：一份 `mobile-tokens.json` → `Theme.ets` / `Theme.kt` |
| G-17 | 伪本地化 + 四语截图矩阵 | 伪语言包 `[Cóñnéct]` 1.6x；归档 `docs/i18n-screens-mobile/{zh-CN,zh-TW,en,ko}/`（en + 360dp 必拍） |
| G-18 | 分屏 E12 | `display` 宽断点 600/840dp，终端页壳切换上下/四宫格（对齐桌面布局集） |
| G-19 | 横屏沉浸 + 悬浮轮盘 E11 | 横屏隐藏顶栏/键条，改浮层轮盘 |
| G-20 | 安卓语言即时生效 | `AppCompatDelegate.setApplicationLocales`（API33+）/ `LocaleManager`（API31-32 `createConfigurationContext` 重启 Activity 兜底）；或明确降级为“重启生效”并改文案 |

---

## 四、与方案直接冲突项（需 YG 决策）

| # | 冲突 | 方案原文 | 现实现 | 选项 |
|---|---|---|---|---|
| C-01 | 单文件 SFTP 上限 | §9 M2「100MB 断点续传」 | `SFTP_DEFAULT_MAX = 16MB` | A) 改方案：移动端定位小文件运维，上限 16MB 并明示；B) 改实现：流式 + `.part` 续传，上限提到 ≥100MB |
| C-02 | 启动锁口令来源 | §2/§7 E3「底层即 Windows 主密码体系（同一口令派生）」 | 独立 6 位 PIN + 本地 verifier | A) 接受独立 PIN（更强可用性，弱于“一套口令”）；B) 引入主密码派生（PBKDF2 同源）作为可选项 |
| C-03 | WebDAV 冲突合并 | §7 E4「冲突按 mtime+设备名提示合并」 | 保守合并“已有不覆盖”，无冲突 UI | A) 保留保守策略（安全）；B) 补 mtime 比较 + 冲突列表页 |
| C-04 | 非四语系统语言回落 | §5.4.3「回落 zh-CN」 | 鸿蒙回退 `en`（`i18n.ets:5,1351`） | 统一改 `zh-CN`（1 行改动，建议直接改） |

---

## 五、附：证据文件索引

- 方案：`docs/mobile-ui-design.md`
- 真机回归：`docs/mobile-regression-result.md`（第 2 棒 + v5.3.3/5.3.4）、`docs/mobile-regression-checklist.md`
- i18n 机制：`scripts/check-i18n-parity.ps1`、`scripts/check-i18n-parity-android.ps1`、`scripts/_len-audit.mjs`、`docs/i18n-risk-list.md`
- 双端 tokens：`harmony/entry/src/main/ets/common/Theme.ets`、`android/app/src/main/java/cn/easyssh/app/ui/Theme.kt`
- 双桥能力：`crates/easyssh-ohos/src/lib.rs`（sftp_* 全量导出）、`crates/easyssh-android/src/lib.rs`（`pub use ssh::{sftp_*}`）
- 待办桩位置：`Tools.ets:636`（forward tunnel）、`TransferQueue.ets:9-16`（xfer-progress）、`Me.ets:2130`（feedback）、`SftpBrowseScreen.kt:64`（⇄）、`HostEditScreen.kt:411,432`（私钥文件导入）、`EasySSHNav.kt:337-338`（扫码/归属地）
- 产物：`harmony/entry/build/default/outputs/default/entry-default-signed.hap`、`android/app/build/outputs/apk/release/app-release.apk`

---

## 六、修复记录（2026-12-11）

> 本节记录 C-01～C-04、两个工程机制缺口、两个小偏差的**修复落点与验证结果**。
> 原则：先改 Rust（双端同一份），再改前端接线，最后跑编译/门禁；**真机验收另开窗口**（本会话无通道授权）。

### 6.0 一览

| # | 原判定 | 修复方案 | 落点 | 验证 |
|---|---|---|---|---|
| C-01 | 🚫 16MB 上限 + 无续传，M2「100MB 断点续传」不可能过 | 新增流式续传通道：64KB 分块、`.part` 半成品、seek 续传、进度回调、取消旗标、上限 8GiB | `crates/easyssh-mobile-core/src/sftp_xfer.rs` + 双端绑定层 + 双端队列 UI | 双 crate `cargo check` 通过；core 单测 4 项通过；双端 App 编译通过 |
| C-02 | 🚫 独立 6 位 PIN + SHA-256，与桌面主密码脱钩 | 主密码 = Argon2id `wrap:v3`（与桌面同参数同格式）包 32B DEK；PIN 用**同一 DEK** 再包一层；生物识别取设备密钥库保护的 DEK 副本；旧 PIN 校验成功后透明迁移 | `crates/easyssh-mobile-core/src/masterpw.rs` + 双端 Me/Lock 页 | core 单测覆盖「主密码↔PIN 同一 DEK、错误口令必失败、改密」 |
| C-03 | 🚫 保守「已有不覆盖」，无冲突 UI | 会话按 `host:port:user` 三方合并：远端新→覆盖、本地新→登记冲突、相等跳过；冲突逐项「保留本机/用远端」裁决；payload 带 `device` + 每条 `updatedAt` | `harmony/.../Me.ets`（`SyncConflict`）、`android/.../MeScreen.kt`（`SyncHostConflict`） | 双端编译通过；四语文案齐全 |
| C-04 | 🚫 非四语回落 `en` | 回退改 **zh-CN**（§5.4.3 原文） | `harmony/.../common/i18n.ets` `detectLang()` | 四语 parity 517×4 全绿 |
| — | ⚠️ 鸿蒙 chips 未截前 5 条 | `chips.slice(0, 5)`，更多经 ▸ 进管理 | `harmony/.../terminal/QuickChips.ets` | 编译通过 |
| — | ⚠️ 鸿蒙 OTA 默认清单是 `ota.example.com` 占位 | 改 `https://easyssh.cn/ota/harmony/manifest.json` | `harmony/.../Me.ets:37` | 编译通过 |
| G-15 | ❌ 词典无构建期抽取/生成 | 新增 `tools/gen-mobile-i18n.mjs`（结构探测 + 内容锚点对齐 + 四语 key 门禁 + 生成 `generated` 片段） | `tools/`、`build/gen/i18n-mobile/`、`docs/i18n-drift-report.md` | `I18N-GATE: PASS` |
| G-16 | ❌ tokens 双端手抄 | 新增 `tools/gen-mobile-tokens.mjs`（方案/鸿蒙/安卓三向比对 + 生成片段） | `tools/`、`build/gen/mobile-tokens/`、`docs/mobile-tokens-parity.md` | 41 项一致 41，`TOKENS-GATE: PASS` |
| 5th | ⚠️ 「一套共享 core」只兑现一半 | 新建 `crates/easyssh-mobile-core`，双端**退化为薄包装**（SFTP 传输循环 + 主密码体系），双端各删约 200 行重复实现 | `crates/easyssh-mobile-core`、`crates/easyssh-{ohos,android}/src/{masterpw.rs, lib.rs, ssh.rs}` | 双 crate `cargo check` 通过；`cargo test` 4 passed |
| 门禁 | — | `tools/check-mobile-mechanisms.ps1`（i18n + tokens + 裸 Text 三合一） | `tools/` | `MECHANISM-GATE: PASS`（裸 Text 违规 0） |

### 6.1 C-01：大文件流式 + 断点续传（M2 验收可过）

**共享实现**（`crates/easyssh-mobile-core/src/sftp_xfer.rs`）：
- `MAX_FILE_BYTES = 8 GiB`（流式读写，不做整文件缓冲；旧「全缓冲」API 仍保留 16MB 仅服务小文件）；
- `download()`：先写 `<local>.part`，完成后 `rename` 落目标 → 中断天然可续；`resume_offset()` 取 `.part` 长度并夹到远端大小；
- `upload()`：远端已有长度 ≤ 本地大小时 seek 续写，否则 `TRUNCATE` 重写；
- 进度每 512KB 一报；`CANCELED = "TRANSFER_CANCELED"` 前缀错误 + 半成品保留。

**绑定层**（签名双端一致）：
- 鸿蒙 NAPI：`sftpDownloadResumable(session, transferId, remote, local, maxBytes?, resume?, onProgress)`、`sftpUploadResumable(...)`、`sftpTransferCancel(transferId)`；进度 TSFN `"p:<已传>:<总>"`；
- 安卓 UniFFI：`sftpDownloadResumable(transferId, session, remote, local, maxBytes?, resume, onProgress: SftpProgressCallback)`、`sftpUploadResumable(...)`、`sftpTransferCancel(id)`；`SftpTransferOutcome{bytes,total,resumedFrom,path}`。

**前端**：
- 鸿蒙 `TransferQueue.ets`：`MAX_XFER_BYTES` 16MB→8GiB；`XferTask` 增 `transferred/total/pauseRequested`；`pump()` 走 resumable + 真实百分比/速度；**运行中新增「暂停」按钮**；暂停=置位取消旗标→`.part` 保留→`resume` 续传；卡片显示 `已传/总 · 速度`；
- 安卓 `PersistentStores.kt` 新增 `ResumableTransferStore`（节流写回 300ms/1%、速度差分、`QUEUED` 态、`TRANSFER_CANCELED`→`PAUSED` 而非 `FAILED`）、`MainActivity` 换用；`TransferQueueScreen` 补 `QUEUED/PAUSED` 分支。

**已知边界**：整目录下载（`sftpDownloadDir`）仍是旧的单发 API，暂停/取消对它无效；安卓传输任务不落盘（进程重启后任务卡消失，`.part` 仍在）。两条都已登记为后续项。

### 6.2 C-02：启动锁与桌面主密码同源

**共享实现**（`crates/easyssh-mobile-core/src/masterpw.rs`）：
- 根 = 32B 随机 DEK；主密码 → `easyssh_core::crypto::wrap_dek(dek, pw)` = `wrap:v3:<salt>:<iv>:<tag>:<ct>`（**Argon2id m=64MiB,t=3,p=1，与桌面主密码和 `.esshbak` 信封同参数同格式**）；
- PIN → `wrap_dek(dek, pin)`（同一 DEK 的第二层包裹，存 securestore `lock.pin.wrap`）→ **PIN 解锁即解出同一 DEK**；
- 生物识别 → 设备密钥库保护下的 `masterpw.dek`（安卓 EncryptedSharedPreferences / 鸿蒙 Asset-HUKS）经 `masterpwImport` 注回进程；
- `masterpwLock()` 立即清零；`init()` 拒绝 <8 位口令。
- 单测：主密码↔PIN 双向解同一 DEK、错误口令必失败、改密后新口令可解、短口令拒绝。

**双端接线**：
- 鸿蒙：`Me.ets` 安全页新增「主密码（与桌面同源）」区块（设置/解锁/修改/立即锁定 + 状态徽标三态）；`pinDialogSave()` 改为「未解锁 → 引导先解锁；已解锁 → `masterpwWrapWith(pin)` 写 `lock.pin.wrap` 并删旧摘要；老用户已有摘要时允许覆盖」；`Lock.ets` 校验优先 `lock.pin.wrap`（`masterpwUnlockWith`），旧摘要校验成功后若 DEK 可用则就地升级；生物识别成功先 `masterpwImport` 再放行；`Lock/Index` 的 `hasPin` 判定改为 wrap 或旧摘要任一存在。
- 安卓：`SecurePinVerifier` 增 `hasMasterpw/setMasterpw/changeMasterpw/unlockMasterpw/lockMasterpw/importDekFromVault`，`verifyPin` 走 wrap 优先 + 旧 SHA-256 自动迁移，`masterpw.dek` 存加密 prefs；`SecurityScreen` 顶部新增主密码区块；`AppLockRow`/`PinSetupDialog` 前置校验；`LockScreen` 三条解锁路径统一 `unlockAndGo()`（先导 DEK 再放行）。

**已知边界**：Argon2id（m=64MiB,t=3）在 `LockScreen.verify()` 主线程执行约 200~600ms（Me 页已切 IO）；只用 PIN、从不用生物识别/主密码解锁的存量用户会长期停留在旧摘要路径（功能正常，仅未升级）；无 `masterpw.dek` 的存量用户需引导设置一次主密码才能获得 wrap 迁移。

### 6.3 C-03：WebDAV 冲突合并（mtime + 设备名）

- payload 增 `device`（鸿蒙 `HarmonyOS`、安卓 `Android`，可被 `me.device` 覆盖）；每条会话带 `updatedAt`（ms）。
- 主机记录增 `updatedAt`：鸿蒙 `HostRecord.updatedAt`（`saveHost` 每次保存打时间戳）；安卓 `SshHost.updatedAt`（`upsert` 只在**非易变字段**变化时打戳——延迟/在线状态更新不算修改，避免测活造成假冲突；拉取带进来的远端 mtime 原样保留）。
- 合并规则（双端一致）：远端独有→新增；`remote.updatedAt > local.updatedAt`→覆盖可迁移字段（**本机凭据 secretRef/authMode 与在线状态保留**）；`<`→登记冲突；相等（含两端都为 0）→跳过。拉取**不再整表覆盖**，本机独有会话保留。
- 冲突 UI：鸿蒙 `conflictDialog()`（列表 + 本机时间/设备名+远端时间 + 「保留本机/用远端覆盖」+「稍后处理」），安卓 `AlertDialog`（同结构）。选择「保留本机」会打新 mtime，避免下次拉取重复判冲突。
- 回执文案改为「已合并：新增 X · 更新 Y · 冲突 Z」。

### 6.4 工程机制：共享 core 的实际收敛范围

新增 `crates/easyssh-mobile-core`（纯 Rust，无 napi/uniffi 依赖）：
- `sftp_xfer`：SFTP 传输循环（双端各删约 150 行重复实现）；
- `masterpw`：DEK 体系（双端各删约 180 行重复实现）。
- 双端 `Cargo.toml` 均为 `path = "../easyssh-mobile-core"`；`cargo check` 双绿，`cargo test` 4 passed。

**未迁移（已登记）**：`ppk`（OpenSSH/PPK v2v3 解析，40KB）、`knock`（fwknop SPA + knockd，14KB）、`tunnel`（网关 WSS loopback 泵，18KB）。三者的公共部分与各自的 `SshSession`/FFI 上下文强耦合，抽取需连 session 抽象一起做，回归面大于本轮收益，留作下一轮。

### 6.5 验证矩阵（本会话实测）

| 项 | 命令 | 结果 |
|---|---|---|
| 共享 core 单测 | `cargo test --lib`（easyssh-mobile-core） | **4 passed**（主密码往返/短口令拒绝/续传偏移/上限断言） |
| 鸿蒙 crate | `cargo check --lib`（easyssh-ohos） | **exit 0**（含共享 core 接入） |
| 安卓 crate | `cargo check --lib`（easyssh-android） | **exit 0**（含共享 core 接入） |
| 鸿蒙 App | `hvigorw assembleHap` | **BUILD SUCCESSFUL**（含新 `.so` 重打包：`entry-default-signed.hap` 10,547,185B @11:56） |
| 安卓 App | `gradlew assembleDebug` | **BUILD SUCCESSFUL**（含新三 ABI `.so`：`app-debug.apk` 447,953,338B @11:56） |
| 鸿蒙 native | `scripts/build-ohos-bridge.ps1 -Arch both -Install` | **exit 0**，arm64-v8a/x86_64 `.so` 已更新进 `harmony/entry/libs/` |
| 安卓 native | `android/build-rust.ps1 -Debug` | **exit 0**：三 ABI（24m46s / 11m48s / 5m50s）+ host cdylib 5m36s；`.so` 已进 jniLibs，bindings 重生成（签名未变） |
| 四语一致 | `scripts/check-i18n-parity.ps1` | **ALL GREEN**（517×4 + MOBILE_TERM_DICT 50×4） |
| 安卓四语 | `scripts/check-i18n-parity-android.ps1` | **ALL GREEN**（312×4，含占位符一致性） |
| i18n 门禁 | `node tools/gen-mobile-i18n.mjs --check` | **I18N-GATE: PASS** |
| tokens 门禁 | `node tools/gen-mobile-tokens.mjs --check` | **TOKENS-GATE: PASS**（41/41 一致） |
| 三合一门禁 | `tools/check-mobile-mechanisms.ps1` | **MECHANISM-GATE: PASS** |

**i18n 生成器的关键结论（影响后续口径）**：桌面 `ui/assets/i18n-dict.js` 的键是**简体原文**、无 `zh-CN` 段；鸿蒙用 `mobile.x.y` 点分 id、安卓用 `mobile_x_y` 蛇形 id —— **三者命名空间不同源**，不能按键名对比。门禁因此只落两条可归责口径：①平台内四语 key 集合一致；②已对齐锚点的译文完整（key 缺失 / en·ko 残留中文）。桌面未分配 id 的 782 条属桌面专属功能面，只做统计不入手机词典（清单 `build/gen/i18n-mobile/desktop-unmapped.json`）。

### 6.6 遗留与下一步

1. **真机验收（必须做，本轮无通道）**：100MB 下载/上传实际续传（杀进程/断网各一次）、暂停→继续进度连续性、主密码首次设置耗时、生物识别 DEK 导入、旧 PIN 迁移、双端 WebDAV 冲突弹层往返。
2. 安卓传输队列不持久化（重启后任务卡消失）；`downloadDir` 不支持暂停/取消。
3. 安卓 `LockScreen.verify()` 需移入协程（Argon2id 主线程 200~600ms）。
4. `ppk`/`knock`/`tunnel` 三个模块的共享化（需先抽 `SshSession` 抽象）。
5. 原报告其余缺口（G-01 转发隧道、G-02 宏执行、G-04 通知栏、G-05 扫码、G-06 反馈、G-07 命令面板、G-08 属地、G-11 快连、G-18 分屏、G-19 横屏轮盘）不在本轮范围，仍按原优先级排期。

---

## 八、复核状态（2026-12-11 18:58 更新，以本节为准）

### 已闭环（原 ❌/🚫 → ✅）

| 项 | 原判 | 现状 | 证据 |
|---|---|---|---|
| **C-01** 100MB 断点续传 | 🚫 16MB 上限+无续传 | ✅ **安卓 + 鸿蒙双端真机 PASS** | 安卓：`.part` 25,624,576B 续传 + sha256 一致；鸿蒙：任务卡 `56%→77.5MB` 暂停冻结 → `继续` → `100% · 100.0MB/100.0MB`（`docs/it-v535b/c01-*.jpeg`） |
| **C-02** 主密码（与桌面同源 Argon2id wrap:v3） | 🚫 独立 PIN | ✅ 安卓真机 PASS（设置+PIN 冷启）；鸿蒙弹框 PASS、保存待验 | `mobile-regression-result.md` 十五节 |
| **C-03** WebDAV 冲突裁决 | ❌ 整表覆盖 | ✅ 安卓真机 PASS | 同上 |
| 1.2.4 tokens 构建期生成 | ❌ 两份手写常量 | ✅ `tools/gen-mobile-tokens.mjs` + 门禁 | `docs/mobile-tokens-parity.md` |
| 5.4.1 词典构建期抽取 | ❌ 手写 | ✅ `tools/gen-mobile-i18n.mjs` + 门禁 517×4 / 312×4 | `docs/i18n-drift-report.md` |
| 5.4.3 非四语回落 zh-CN | 🚫 回落 en | ✅ `detectLang()` 回落 `zh` | `harmony/.../common/i18n.ets` |
| **E5 通知栏会话/传输状态** | ❌ 无实现 | ✅ **安卓已实现**（本轮） | `notify/NotifyCenter.kt` + `notify/TransferService.kt` + 清单注册 + Store 四处接线；APK v5.3.8 |
| **6.4.5 常驻进度 / 6.4.6 前台服务** | ❌ | ✅ **安卓已实现**（同上，`foregroundServiceType=dataSync`，切后台不被回收） | 同上 |

### 仍未完成（按设计文档优先级）

| 优先级 | 项 | 缺什么 | 预估 |
|---|---|---|---|
| **P0** | **E6 扫码接力** | 手机端无扫码入口、无 handoff URI 解析（桌面出码已具备） | 2–3 天（相机/扫码 API） |
| P1 | 2.15 反馈页（双端） | `Me.ets:2130 TODO(NAPI-GAP feedback)`；安卓无页面 | 0.5 天 |
| P1 | 6.2.3 私钥文件导入 / 扫码导入 | 仅粘贴可用，文件导入仍是 stub；扫码 ✗ | 1 天 |
| P1 | 6.4.2 ⇄ 一键对传 | 只有注释，无实现 | 0.5 天 |
| P1 | 6.7.1 命令面板 | 双端无 palette | 1 天 |
| P2 | 6.1.5 下拉刷新批量测活（默认关） | 双端无下拉刷新 | 0.5 天 |
| P2 | 5.5.2 伪本地化测试 | 无伪语言包/脚本 | 0.5 天 |
| P2 | 5.5.3 四语真机走查归档 `docs/i18n-screens-mobile/` | 无归档目录与四语矩阵 | 0.5 天（需真机） |
| P2 | E9 桌面快连（shortcuts 最近 4 会话） | 无 `shortcuts.xml` / 鸿蒙 shortcuts | 0.5 天 |
| P2 | E12 折叠屏/平板分屏（600/840dp） | 无断点布局 | 1–2 天 |
| P2 | E14 会话输出分享成图 | 仅导出文本 | 0.5 天 |
| P2 | M3 敲门→连接全链路、宏 5 步执行 | 仅到「敲门成功」提示；宏无终端执行入口 | 1 天 |
| P2 | M6 平板四宫格 / 无障碍专项 / 四语走查 | 均缺 | 1–2 天 |
| — | 鸿蒙侧 E5/6.4.5/6.4.6 | 鸿蒙通知/前台任务未做 | 1 天 |

> 说明：以上为**设计文档仍未覆盖项**的清单，与已完成的 C-01/C-02/C-03 等核心验收分开统计；核心三条已双端闭环（鸿蒙 C-02 保存、C-03 待最后验证）。

### 九、E5 / 6.4.5 / 6.4.6 双端实现完成（2026-12-11 20:12）

| 平台 | 实现 | 产物 |
|---|---|---|
| **安卓** | `notify/NotifyCenter.kt`（渠道 + 进度通知 + 完成/暂停/失败文案 + 3 秒自动撤销）+ `notify/TransferService.kt`（前台服务 `dataSync`）+ 清单注册 + `ResumableTransferStore` 四处接线 + `MainActivity` 初始化 | APK v5.3.8 `438,723,870B` |
| **鸿蒙** | `common/xfer-notify.ets`（`notificationManager` 通知 + `backgroundTaskManager.startBackgroundRunning(DATA_TRANSFER)` 后台长时任务）+ `TransferQueue` 进度/终态接线 + `TerminalPage` 入队前 `bindXferContext/startXferBackground` | HAP `10,632,960B @20:12` |

已知平台约束（编译期验证，非猜测）：
- 鸿蒙 `NotificationRequest` **没有 `progress` 字段** → 进度用文案百分比呈现，无系统进度条；
- `wantAgent` 模块不导出 `WantAgent` 类型 → 用 `await getWantAgent()` 推导；
- 后台长时任务需 `ohos.permission.KEEP_BACKGROUND_RUNNING`（已加 `module.json5` + `reason_bg_running` 字符串）。

**状态**：双端**代码完成、编译通过，均未真机验证**。验收判据：
1. 传输中通知栏出现进度文案；
2. 切后台传输继续（安卓 `dumpsys activity services` 有 `TransferService`；鸿蒙 hilog 有 `bg task started (DATA_TRANSFER)`）；
3. 完成 3 秒后通知消失。

### 十、5.5.2 伪本地化（2026-12-11 20:21）

原判 ❌「全仓无伪语言包/伪本地化脚本」→ 已补齐：

- 新增 `tools/gen-pseudo-locale.mjs`：按 **1.6x 膨胀 + `⟦⟧` 包裹** 生成伪语言；
  中文/韩文用可见占位符 `·` 保留原字符数（专门暴露宽度溢出）；
  **保留 `%1$s`/`%d` 等格式化占位符原样与顺序**（避免格式化崩溃）。
- 产物：
  - Android `android/app/src/main/res/values-en-rXA/strings.xml`（**312 keys**，XML 校验通过）
  - 鸿蒙 `harmony/entry/src/main/ets/common/i18n.pseudo.ets`（**484 keys**）
- 门禁：`scripts/check-i18n-parity-android.ps1` 仍 **ALL GREEN**（伪语言目录不参与四语 parity 比对）。

用途：系统语言切到「English (XA)」后截图，任何被截断/溢出/硬编码中文的地方会立刻显形（设计文档 §5.5.2 要求「方括号 + 1.6x，CI 截图 Fail」——截图环节待真机窗口执行）。

### 十一、E9 桌面快连（2026-12-11 20:44）

原判 ❌「无 `shortcuts.xml` / 无 widget 资源」→ 已实现**动态快捷方式**方案（更适合"最近 4 会话"语义）：

- 新增 `ui/ShortcutE9.kt`：
  - `ShortcutE9.update(ctx, hosts)` —— 按 `updatedAt` 倒序取前 4 台主机，发布为动态快捷方式（短标签=主机名，长标签=`user@host:port`），intent 携带 `hostId`；
  - `PendingShortcut` —— 暂存/一次性消费待打开的 hostId，避免旋转或重建时重复导航。
- `MainActivity`：冷启解析 `ACTION_OPEN_HOST` → 存入 `PendingShortcut`；`lifecycleScope` 收集 `hostStore.hosts` → 每次变化刷新快捷方式；无主机时清空动态项。
- `EasySSHNav`：`LaunchedEffect` 消费 `PendingShortcut` → 直接 `navigate(Routes.terminal(hostId))`。

产物：`app-debug.apk` BUILD SUCCESSFUL（**未真机验证**）。验收：长按桌面图标应出现最多 4 个会话；点任一项直达对应终端。

> 说明：采用动态快捷方式而非静态 `shortcuts.xml`，因为「最近 4 个会话」是运行期数据；静态项（新建/传输/工具）可作为后续补充。

### 十二、真机验收进展（2026-12-11 21:32 更新）

| 项 | 状态 | 关键证据 |
|---|---|---|
| C-01 ①②③④⑤（鸿蒙） | **全部 PASS** | 四判据截图 c01-task2/paused/resumed/done.jpeg；⑤ `c01-upload-evidence.txt`（删远端→上传→524288B/mtime 21:03:15 + `bytes=524288` 日志） |
| C-02（鸿蒙）保存/持久化/解锁 | **全部 PASS** | v1.json / v3.jpeg / v5.json / c02-unlocked.jpeg（含 F-26 修复后解锁成功） |
| **E5 + 6.4.5 + 6.4.6（鸿蒙）** | **四条全 PASS** | ①`e5-allow.jpeg` 授权弹窗 ②`e5-notification.jpeg`「big100.bin 35.0MB/100.0MB 35%」③`bg task started (DATA_TRANSFER)` ④`bg task stopped`（完成→释放 3.85s）+ `e5-cancel.jpeg` |
| 安卓 E5（通知+前台服务） | 代码完成，**未验** | APK v5.3.8/5.3.9 |
| E6 扫码接力 | 安卓真机 PASS（解析+保存预填）；鸿蒙代码完成未验 | ui-04~07.xml |
| E9 桌面快连（安卓） | 代码完成，未验 | ShortcutE9.kt |
| 5.5.2 伪本地化 | 资源已生成（312/484 key），截图未验 | values-en-rXA/strings.xml |
| 6.2.3 私钥文件导入 | 安卓 PASS（SAF，439,119,045B@21:25）；鸿蒙进行中 | HostEditScreen.kt 448–459 |
| 6.7.1 命令面板 | 鸿蒙 PASS（编译+HAP 10,663,929B@21:24），**真机未验** | paletteSheet() 3350–3407 |

**缺陷闭环（鸿蒙）**：F-19 / F-21 / F-22 / F-24 / F-25 / **F-26（解锁绑错字段）** / **F-27（列本地 mkdir 抛错致上传不可用）** / EasySSH-F-28（backgroundModes 缺失）/ EasySSH-F-29（通知授权未请求）/ F-30 变体（授权调用过早）。
