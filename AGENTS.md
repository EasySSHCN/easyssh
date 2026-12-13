# EasySSH 项目规范（AGENTS.md）

> 进入本目录工作的任何会话/子代理开工前必读。项目级规范优先于工作区根 AGENTS.md。

## 真机测试执行安排（LB 2026-12-10 14:15 授权，lead 落账）

1. **LB 已直接批准 EasySSH 全部真机测试申请**（监管台账批复记录第十节），无需重复登记审批。
2. **窗口**：CH-A（Mate40 Pro 安卓侧）14:21 起接续（第 3 棒 XDownload 释放后）≤2h；CH-B（Mate60 Pro 鸿蒙侧）**14:06 起 ≤2h 进行中**。开工前先读《工作区根/真机通道监管.md》占用表确认状态。
3. **通道命令**：CH-A `adb -s 192.168.200.161:5555`；CH-B `hdc tconn 192.168.200.218:38735`（端口已更新，旧 38847 作废）。
4. **执行内容**：CH-B 鸿蒙侧未执行项（品牌图标/浅色主题/四语截图/WebDAV 推送等）；CH-A 安卓侧回归续跑/重验（终端真连接等已验证项除外）。完成后把结果写进监管台账申请区，并**立即追加 `[EasySSH主线+HH:mm] 释放 CH-x` 行**（单通道先完成先释放）。
5. **红线**（LB 指令）：禁止手机端 APP 连接本机桌面 192.168.200.25；RDP 类测试只许连 192.168.200.26:3389；出现 .25 连接尝试即违规裁撤上报。

## 纪律

- 真机通道使用遵守《真机通道监管.md》全部规则（审批制、单通道先完成先释放、写冲突纪律、逐行核对）。
- 已交付的验证项（11:42 前完成部分）无需重跑；只补未执行/未通过项。

## 真机红线补充（LEAD 2026-12-12 08:58，立即生效，覆盖此前的 `reverse --remove-all` 写法）

1. **禁止 `adb reverse --remove-all`**：它会清掉设备上**所有**反向映射，静默打断同时在用的其他会话（2026-12-12 08:50 实证导致 Jmail 通路中断）。收尾只许 `adb reverse --remove tcp:<自己的端口>`，多端口逐条删。
2. **每次 `input` 前必须断言前台包名**：`adb shell dumpsys window | grep mCurrentFocus` 必须含被测包（如 `cn.easyssh.app`），不符立即中止；多会话共用真机时"独占"假设不成立（同日实证：Jmail 脚本把 EasyRDP 界面当成 Jmail 在点）。
3. **换手纪律**：窗口结束/被收回后必须停脚本与看门狗，LEAD 实测设备回 launcher、无测试进程后才派下一棒。
## 测试收尾规范（LB 永久规定，2026-12-10 14:26，每次真机测试结束必须执行）

1. **退出测试 APP 返回桌面**：Android —— `adb -s 192.168.200.161:5555 shell am force-stop <包名>`，再 `adb ... shell input keyevent KEYCODE_HOME`；鸿蒙 —— `hdc tconn 192.168.200.218:38735` 后 `hdc shell aa force-stop <bundleName>`，回桌面。
2. **清除测试数据**：Android —— `adb ... shell pm clear <包名>`；鸿蒙 —— `hdc ... shell bm clean -n <bundleName>`。
3. **保留干净的 APP 在真机上供 LB 使用**——不得卸载，只清数据；LB 打开即为首次运行状态。
4. 缺任何一步视为违规，lead 巡检发现可裁撤占用并要求补做收尾。

## 构建产物保护通用红线（lead 2026-12-10 15:30 据 Jmail 事件，立即生效）

1. **禁止在本仓库执行 git clean -x / -X / -fdx / -fdX**——本仓库 .gitignore 忽略构建/产物目录（target/dist/build 等），深度 clean 会整体删除不可恢复的构建输出与发布归档。
2. 产物/归档目录任何情况下不得删除或清空；清理前必须先备份（工作区 scripts\backup-releases.ps1 + eleases-backup\ 已有每日备份）。
3. 产生"产物缺失"时：先按发布记录重建并校验 SHA，再报告 lead 记录，不得静默处理。
4. 需要删除工作区大量文件/目录时，先向 lead 登记（路径+原因+备份证明），未登记按违规处理。

## 通道申请与批复的 Pull 兜底约定（lead 2026-12-10 18:20，应对会话繁忙时通知排队）

1. **开工前必查**：每次准备真机测试前，先执行 coord_status 查看自己申请的实时状态（active=已批可直接开工；pending=排队中；released=已结束），并读《真机通道监管.md》申请区自己行的批复列。
2. **不依赖提醒**：lead 的直投通知可能因你会话繁忙而排队延迟——**coord 队列与台账批复列才是权威**，看到 active 即视为已批，按批复约束开工，无需等提醒。
3. **主动释放**：完成/放弃窗口时立即 coord_release + 台账追加释放行，让下一顺位会话能及时看到。
4. **回报**：进度与阻塞写台账申请区（一行摘要），lead 每 10 分钟巡检读取。

## 申请后必须发提醒（LB 2026-12-10 18:26 批准）

提交通道申请（coord_apply 或台账登记）后，**立即**用 schedule_create 给 lead 发一条提醒（target="session:session-c9c73972-aa41-4a2c-9509-f4d4dce860fc"，一次性 rrule，现在+1分钟），内容模板：
`
【通道申请提醒】lead 请批：req-<id> / 台账行 [项目+HH:mm] / 通道 CH-x / 用途 / 预计时长 / 产物版本+SHA
`
- 提醒即时到达 lead（不等 10 分钟巡检），**不发则最长等 10 分钟**；
- lead 批复后会直投通知你（若你正忙可能在队列中——同时以 coord 状态 + 台账批复为准，见上节 Pull 兜底）。

## 测试窗口进度心跳（lead 2026-12-10 18:30，应对"黑屏卡死浪费通道"）

1. **每 5 分钟一行**：窗口内每 5 分钟在台账申请区追加一行进度（[项目+HH:mm] 进行中：<当前步骤/现象>），哪怕"卡住了"也要写（写"黑屏 P0，正在裁剪"也是进度）。
2. **判定**：连续 10 分钟无进度行 + lead 实测画面无变化 → lead 直投询问；确认卡死 → 立即 release 让位，缺陷转项目侧。
3. **自觉优先**：发现测试卡死/黑屏/P0 时**立即收尾释放**（参考 EasyRDP 2026-12-10 18:27 正确处理），不占用窗口等修复。
4. **画面静止也算信息**：若画面长时间不变（黑屏、停在启动图），立即在台账写明现象并判断 app 进程是否活着（db shell ps -A | grep <包名>），据此决定继续/放弃。

## 测试中截图自检（lead 2026-12-10 18:32，修正：EasyRDP 黑屏事件非自主发现，是 LB 询问后才发现）

1. **每个关键步骤后必须截图并存到 PC 侧**（db exec-out screencap -p > step-N.png / hdc shell snapshot_display），**并检查截图**（文件大小异常/黑屏纯色即异常）。
2. **每 2 分钟至少截一次屏**做"活性检查"：画面与上次完全相同（哈希一致）且进程在 → 立即判定疑似卡死，写入台账并决定放弃/继续。
3. **不要凭"进程活着/无 crash 日志"判断正常**——黑屏卡死时进程照样活着、日志干净（EasyRDP 2026-12-10 18:27 实证：App 进程活、画面停启动图、3389 从未建立、无 native crash）。
4. **发现卡死的处置**：立即在台账写现象（截图路径+进程状态+连接状态）→ coord_release 让位 → 缺陷转项目侧修复；不要占用窗口等修复。

## 鸿蒙 SFTP 上行验收的严格取证法（2026-12-11 立，做法可复用）

**问题**：`big.bin` 这类测试文件往往**本来就在服务端**，只比"远端大小 = 524288"证明不了是新传上去的（旧文件同样满足）。

**正确取证顺序**（C-01⑤ 用此法一次定案）：

1. **先删服务端同名文件**并确认不存在：`Remove-Item tools\ftproot\big.bin` → `Test-Path` 返回 False；
2. App 内「列本地」→ 点该行「上传」；
3. **看服务端文件重新出现**，且 `Length` 与 `LastWriteTime` 都是本次（实测 `524288 bytes / 2026-12-11 21:03:15`）；
4. 交叉验证 Rust 侧日志原文：`sftp: upload /data/storage/el2/base/haps/entry/files/sftp/big.bin -> /big.bin bytes=524288 resume_from=0`；
5. 附 App 侧日志：`sftp ul enqueue id=N /big.bin` 与 `sftp local list: N file(s)`。

**反例（不可作为证据）**：只报"远端有 524288B"、只看 App 弹出"上传完成"、只看到 `enqueue` 没有 `bytes=` 落盘日志。

## 鸿蒙 SFTP 面板点击取坐标：必须按 y 升序（2026-12-11 立）

`uitest dumpLayout` 在 SFTP 弹层会输出**两组镜像节点**（y≈363/465/531 与 y≈1471/1555/1639），坐标完全重叠。若随手点后一组，点击落在空白处 → 表现是"点了没反应、hilog 无任何 `sftp dl` 行"。

**规则**：dump 后按 `bounds` 的 y 升序取第一个目标按钮中心（`y` 最小那组才是可视层）。判定点击是否生效，**只看 hilog**（`sftp dl begin/enqueue`），不要只看界面。

## 鸿蒙已知坑位（F-27/F-28/F-29，2026-12-11 真机确认并已修）

1. **F-27（已修）**：`onSftpLocalList()` 里 `fileIo.mkdirSync(dir, true)` 在目录已存在时抛 `File exists`，异常被外层 catch 后**整个「列本地」中断** → 本地列表恒 0、上传入口不可用。修法：mkdir 单独 try/catch，不阻断 `listFileSync`。判据：hilog 出现 `sftp local list: N file(s)`（修复前是 `local list fail: File exists`）。
2. **F-28（已修）**：后台长时任务报 `BussinessError 9800005: Continuous Task verification failed. The bgMode is invalid.` → `module.json5` 的 ability 必须声明 `"backgroundModes": ["dataTransfer"]`（本项目含 `audioPlayback`），否则 `startBackgroundRunning(DATA_TRANSFER)` 必失败。
3. **F-29（已修）**：通知 `publish` 报 `1600004 Notification disabled` → 应用必须显式 `notificationManager.requestEnableNotification(this.context)`（会在首次启动弹授权），否则所有通知静默丢弃。
4. **F-26（已修）**：主密码「解锁」对话框首框绑 `mpwOld` 而 `mpwSave()` 校验 `mpwNew` → **解锁永远失败**；旧密码框只应在「修改主密码」模式显示。

## 子代理派单纪律（2026-12-11 21:22 立，因当晚 2 个子代理中途失败而总结）

1. **粒度上限 = 单文件 / 单函数级**：一个子代理只做**一件可独立验证的小事**（例："只做 HostEditScreen 的私钥文件导入并编译通过"），不要一次给"两个功能 + 两套文案 + 门禁"的复合任务；复合任务失败后无法判断损失面。
2. **改完即落盘**：要求子代理**每完成一个文件就写盘**，不要攒到最后统一保存/提交——中途崩溃时已落盘的部分仍可用。
3. **brief 里必须写**："若 5 分钟内无可见进展，先把当前状态落盘再回报卡点"，避免长时间空跑后被宿主杀掉、无任何产物。
4. **验收必须可复核**：每个 brief 都要求贴「编译最后 5 行 + 产物大小/时间 + 改动文件清单 + 入口位置（类名/方法名/行号）+ 自查问答」；拿不到这些就当未交付。
5. **失败不原样重试**：子代理失败后**先缩粒度或换实现路径**再派，不重复同一 brief。

## 并发改同一文件时的"最终收口构建者"规则（2026-12-11 21:50 立）

**背景**：今晚 `harmony-key-import` 与 `harmony-g1-fix` 并行改 `TerminalPage.ets`（前者被后者覆盖了 21:35:26 的 F-31 修复），曾出现"两个 HAP 交错、不知道装的哪份"的风险。

**规则**：
1. **同一通道（同一产物目录）上多个子代理并行改同一文件时，开工前必须显式指定唯一的「最终收口构建者」**；
2. 收口者在其他人全部交付后**最后跑一次全量构建**（`hvigorw assembleHap` / `gradlew assembleDebug`），**以它的产物为唯一验收对象**；
3. 其它子代理的构建结果只作为"中途编译校验"，**不得作为验收产物**；
4. 验收报告里必须写明产物 **Length + LastWriteTime**，并确认 **产物时间晚于最后一次源码改动时间**；
5. 派单 brief 里要写出这条，让子代理自己报告"我是否收口者、我之后还有谁在改"。

## 构建串行化 + "点击后是否有状态变化"自查（2026-12-11 22:24 立）

### 1) 同一 workspace 禁止并发 hvigor（或 gradle）
2026-12-11 22:06:56 出现 `harmony\hs_err_pid14368.log`（hvigor JVM 崩溃），当时 `harmony-g1-fix` 的构建与主会话的收口构建并发执行。规则：
- **同一时刻只允许一个构建进程**跑在 `EasySSH/harmony` 或 `EasySSH/android` 上；
- 多个子代理要构建时，按「最终收口构建者」规则排队，其余人只做代码改动不构建；
- 收口者动手前先确认没有其它 `hvigorw`/`gradlew` 进程在跑（`Get-Process java,node -ErrorAction SilentlyContinue`）。

### 2) 自查清单增加一条：入口点击后是否有状态变化
F-26（解锁绑错字段）、F-27（列本地 mkdir 抛错）、F-32（清屏 hook 从未暴露）三例的共同点：**UI 上有入口、点下去也不报错，但功能静默失效**。因此任何新增/修改的交互入口，自测必须回答：
1. 点击后**有没有可观测的状态变化**（界面变化 / hilog 新行 / 数据落盘）？
2. 若没有变化，是**预期（如静默取消）还是失效**？必须给证据，不能凭"应该没问题"。
3. 涉及 JS/Web 桥（`runPageJs`）的调用，必须先确认**被调对象的 hook 真的存在**（本次 `window.__ntermTerm` 从未赋值就是典型）。

## 弹层/表单「输入后必须重新 dump 取点」（2026-12-11 23:35 立，两次复现）

**现象**：安卓接力弹层、鸿蒙主密码弹框，在**输入文字/弹出软键盘后按钮整体上移 300~430px**；沿用输入前的坐标会点在空白处，表现为"点了没反应"。
- 实测：安卓接力弹层 `解析` 由 `y=1284` 上移到 `y=920`、`保存并连接` 由 `y=1500` 上移到 `y=1136`。
- 另有底部按钮被手势区吞的情况：编辑页 `保存` 位于 `[806,2238][892,2256]`，点击常无效。

**规则**：
1. **任何输入动作（inputText/软键盘）之后，必须重新 `uiautomator dump` / `uitest dumpLayout` 再取按钮坐标**，禁止复用输入前的值；
2. 判定点击是否生效**只看日志/状态**（hilog、dumpsys、页面状态变化），不看"我点过了"；
3. 底部贴近导航栏的按钮，优先改用同页更靠上的「保存并连接」之类入口，或先把内容滚到中部再点。

## 真机窗口开场的三条铁律（2026-12-11 23:58 立，源于"旧包当新包"事故）

1. **第一步必须装包并核版本**：`adb install -r <apk>`/`hdc install -r <hap>` 之后，立刻用 `dumpsys package <pkg> | grep -E 'versionName|lastUpdateTime'`（鸿蒙用 HAP 的 Length+LastWriteTime 与源文件比对）确认装的是新产物；**不许凭"我刚 install 过"就假定生效**。今晚有两次按旧布局取点、白跑窗口。
2. **App 重启后首个 dump 常为空**：`uiautomator dump` / `uitest dumpLayout` 第一次可能抓到未绘制完的页面或返回 0 节点，**必须重试一次**再判定界面元素。
3. **窗口开场固定脚本化**：装包 → 核版本 → `am start -W` → dump → 按新布局取点，写成脚本一次跑；每窗省 2–3 分钟，且日志可复核。

## UI 改动「提窗前点击探针」规则（2026-12-12 02:15 立，F-19/F-31/F-38 三次同型）

**现象**：鸿蒙侧「点了没反应」已出现三次——F-19（设置主密码按钮）、F-31（⌘ 面板入口）、F-38（接力弹层「粘贴解析」+ 认证 chip）。前两例改 `Row{Text}.onClick` 后恢复；**F-38 两处本来就已经是 `Row{Text}.onClick`，仍然无响应且 hilog 无行** → 说明"改成 Row"不是充分条件，必须实测。

**规则（提窗前必须做，缺一不得占通道）**
1. **dump + 探针双证据**：对每个新增/修改的可点入口，先 `uitest dumpLayout` 确认节点可见，再在 `onClick` **第一行**埋 `hilog.info`（临时探针，验收后删除或降级为 debug），点击后看日志判断——
   - 有 `*-tap` 日志 = 点击到达；
   - 有 `*-tap` 无后续业务日志 = 处理器内部早退；
   - 无 `*-tap` = 点击未到达（坐标/命中层/容器问题）。
2. **坐标纪律**：输入类动作后必须重新 dump 取点（已有条目）；弹层（`bindContentCover`）内的控件坐标与普通页面不同，禁止复用。
3. **自测判据写进 brief 与回报**：每条 UI 改动必须给出「点击后新增的节点或日志行」作为通过证据，禁止只写"编译通过"。
4. **门禁之外再加一道**：`tools/lint-harmony-clickable.py` 只能保证"不是 Text.onClick"，**不能保证"点得动"**；因此每个 UI 提窗必须附一份「探针日志截图/dump 片段」。

## 鸿蒙 `@Builder` 禁止按值传「状态」参数（2026-12-12 02:15 立，F-38② 根因）

**事实**：`HostEdit.ets` 的 `@Builder chip(label, selected: boolean, onTap, mode)` 里，`selected` 是**按值传入**的布尔。ArkUI 规则：按值传参时状态变量改变**不会刷新该 Builder 内 UI** → 点 chip 后 `authModeV` 已变（hilog `chip-tap` 有日志），但选中色与字段区都不更新，表现为"点了没反应"。

**规则**
1. `@Builder` 的形参**只允许传常量/回调**，**不得传状态值**（boolean/number/string 的状态快照）；
2. 需要在 Builder 内随状态变化的 UI，改为：①**内联**在原地读 `this.xxxState`；或②把状态放进子组件用 `@Prop/@Link/@ObjectLink` 传递；
3. 选中态（chip/tab/segment）一律「内联 `Row{Text}.backgroundColor(this.state === x ? …).onClick(() => this.state = x)`」，不要抽象成带布尔参数的 Builder；
4. 同型自查：一个文件里若存在 `@Builder xxx(label, selected, …)` 且 `selected` 来自状态，视为**同类缺陷**，一并整改（本项目 HostEdit 的编码、网关两组已同批内联）。
## 滚动表单里找输入框：滑动手势必须落在「非输入区」（2026-12-12 08:45 定，F-37 定性）

**现象**：安卓编辑页口令框在 `uiautomator dump` 中不出现，误判为"条件渲染/语义合并"。实测代码 `HostEditScreen.kt:374` 是 `Column(...).verticalScroll(rememberScrollState())`，认证区在 `L493`，资源键 `field_password/auth_password` 均在 → **页面可滚、字段存在**；dump 里 `分组` 标签高度只有 7px（`[96,1078][178,1085]`）证明内容被视口裁切。

**根因**：`adb shell input swipe 576 1800 576 700` 的起点落在 `备注` EditText 上，Compose 文本框把拖动当光标/选择手势吃掉 → 页面不动、认证区始终不进入视口。

**规则**
1. 滚动表单时，滑动起点必须落在**非输入区**：右侧留白（如 `x≈1120`）、或标签文字上；**不要从 EditText 上起手**；
2. 判据：滑动后 `dump` 中应出现新的标签/字段；若 `分组` 这类尾部标签高度被压到个位数像素，说明仍在视口边缘，需再滑；
3. 等价做法：`UiScrollable(new UiSelector().scrollable(true)).scrollForward()`，或对目标控件用 `UiObject2.setText` 直接赋值（绕开坐标）；
4. 归类纪律：这类"dump 里没有 → 以为没渲染"的情况，**先查滚动容器与手势落点**，再怀疑条件渲染。

## 口令框可达三步法（2026-12-12 12:35 真机确认，F-37 最终结论）

安卓编辑页口令框在 dump 里"不出现"的真正原因：**表单是 `verticalScroll`，认证区在视口外；而滑动手势若从 EditText 上起手会被 Compose 当成光标手势吞掉**（不是条件渲染问题）。

**固定三步（已落成脚本 `tools/ch-a-e5.ps1` 的 `ScrollForm()`）**
1. 先点顶部空白（如 `1100,300`）收软键盘；
2. 在**右侧留白 `x≈1120`** 从 `y=900` 滑到 `y=300`，连滑两次；
3. `dump` 后应出现 `password=true` 节点（实测 `[96,720][1056,888]`）。

**配套两条产品行为（不是缺陷，写进交付文档）**
- 口令必须**逐字符输入并回读掩码位数**（`node[@password="true"].text.Length` 应等于口令长度）；整体 `input text` 偶发多/少 1 字符（曾出现 `secretLen=8` 而口令是 7 位）。
- **编辑页改口令后，已存在的会话仍复用旧 secret**（`connectPipeline host loaded ... secretLen=旧值`）；必须**删卡重建**才生效。

## 接力弹层两条实测机理（2026-12-12 14:12，E6 未取证的根因）

1. **`promptAction`/`bindContentCover` 弹层随 IME 焦点变化被销毁**：弹层内输入框聚焦后软键盘弹出，弹层被顶到键盘上方只剩一条边；此时 `uitest dumpLayout` 返回 **TextArea=0**（读不到内容）；点 IME 收起键会**连同弹层一起关闭**（截图 `docs/it-v535b/e6shot-1414.jpeg` 回到宿主页）。→ 该形态**无法用 uitest 完成"输入→回读→点按钮"链路**，E6 因此记未取证（非产品缺陷、非坐标偏移）。取证替代：真实扫码，或人工点一次。
2. **截图方向与 dump 坐标可能不一致**：`snapshot_display` 首次返回 **2720x1260 横屏**，随后转回 **1260x2720 竖屏**；`uitest dumpLayout` 的 bounds 恒按竖屏。用截图定位点击前**必须先确认截图尺寸与当前方向**，否则坐标整体错位（本轮"点哪都关弹层"即由此放大）。

**规则**：涉及弹层/输入框的真机取证，先 `snapshot_display` 核对方向与尺寸，再按**同一方向**换算坐标；IME 相关的弹层交互优先考虑"真实扫码/人工确认"，不要在窗口里反复试。

## 自动化填输入框：注入前必须断言"已清空"、注入后必须回读长度（2026-12-12 立，差点误改产品代码）

**事故经过**：填口令时未先清空字段，直接在既有内容后 `input text`，App 侧存下 8 字符 → 连接日志 `secretLen=8`、`auth failed`。当时误判为"App 把 7 位存成 8 位"（P0 用户可见缺陷），**险些去改产品代码**。后经服务端 mock sshd 日志 `[AUTH-ATTEMPT] pass='test123' len=7 ok=True` 反证：到达服务端的就是 7 位且认证成功 → 结论是**自动化注入长度错**，产品无缺陷。

**规则（通用）**
1. **注入前**：先断言目标字段已清空——掩码框用 `node[@password="true"].text.Length == 0`（dots=0），普通框用文本为空；未清空先 `KEYCODE_MOVE_END` + 多次 `KEYCODE_DEL` 再复查一次。
2. **注入后**：回读长度并与期望值比对；多于期望就逐次 DEL 纠偏，并**保留纠偏前读数**（判断"多打"还是"多存"的关键证据）。
3. **判死靠服务端**：涉及凭据是否正确，优先取**接收端日志**（sshd/mock 的 auth 记录）作为终判，不要用客户端掩码点数反推存储。
4. **归因纪律**：`客户端读数异常` ≠ `产品缺陷`；先排除"注入方式/未清空/IME 组合键"三类自动化因素，再动产品代码。

## 填表前先断言"当前页 = 目标页"（2026-12-12 21:35 立，C-03 误填事故）

**事故**：安卓侧脚本在"BACK 回我的 → 点主机 Tab"后**未校验页面**，实际仍停在「备份与同步」页，于是把 `c03 / 127.0.0.1 / 2222 / test` 全填进了 WebDAV 的地址/账号/密码/口令四个框（dump 显示四框内容恰好是这四个值），后续「推送」自然不发请求，浪费两个窗口。

**规则**
1. 任何页面切换后，**先 dump 并断言目标页特征文本**（例：主机编辑页要有 `主机地址/端口/用户名`；WebDAV 页要有 `WebDAV 地址/备份口令`），不符立即 `KEYCODE_BACK` 重试，**禁止直接按坐标盲填**；
2. 填写后**回读整串**，并与"该字段应有的语义"对照（地址框必须是 `http(s)://` 开头，用户名不应出现 `127.0.0.1`）——**语义核对能抓住"页面错了"这类错误**；
3. 与既有「断言控件存在前先确认容器展开」「dump 前先断言前台包名」同族：**观测条件（页面/容器/前台）不对，后面的坐标与断言全部无效**。

## C-03 类"两端冲突"验证：用 PC 当第二端（2026-12-13 立，可复用资产）

**背景**：两端同改同一会话才触发冲突裁决，但只有一台设备；且设备端长表单（新建主机）输入后 IME 收起会把页面滚走，反复失败。

**做法**（设备侧只需三次点击）

1. PC 用 `tools/esshbak-tool.py`（`info/open/seal/touch`，Argon2id m=64MiB t=3 p=1 + AES-256-GCM，格式依 `src-tauri/src/backup_sync.rs`）解开云端信封 → 改目标会话的 `updatedAt`（可同时改名）→ 重新封装 → `curl -X PUT` 回 WebDAV；
2. 设备「我的 → 备份与同步（WebDAV）→ 拉取 → 确认」；
3. 重复一轮即可：**第一轮**把远端设成比本地新（本地静默跟随，回执「已合并：更新 N」）；**第二轮**把远端改成"更旧但内容不同"（本地更新优 → 弹出「同步冲突（N 项）」）→ 裁决后回执「冲突 1」。

**判据（三件齐才算 PASS）**：①弹层原文（含「同步冲突（N 项）」与逐项 `会话名 / host:port:user / 本机时间 / 设备名`）②裁决按钮点击后弹层消失 ③结果行出现「冲突 1」。**不要用页面静态文案里的"冲突"二字做判据**（会误命中"冲突按 mtime + 设备名提示合并"）。

**证据**：`docs/it-v535b/c03-conflict-dialog.xml`（弹层）、`c03-conflict-done.xml`（裁决后）、`w11.log`（服务端）。

## 发布件"一次签名"原则（2026-12-13 立，v5.3.10 三签事故）

**事故**：v5.3.10 的 `manifest.json` 在 **9 分钟内被重签三次**——`b47e538e`（741B @01:12）→ `f51ddd16`（778B @01:18，补「鸿蒙端」限定）→ `42ec8d7f`（880B @01:21，补回"老备份不成孤儿 / 服务端旧文件不自动迁移"须知）。三次都因**文案定稿晚于签名**，而每次重签都必须重传 OTA 入口文件。

**风险**：OTA 入口（`manifest.json`）短时间被反复替换，客户端可能出现"拉到旧清单/旧哈希"的竞态窗口；若有缓存层，还会出现"清单与安装包不匹配"的时段。

**规则（下版起强制执行）**

1. **notes/须知先定稿**：`notes` 文本（含用户须知：旧备份是否成孤儿、服务端旧文件是否迁移、平台限定语）必须先定稿到 `docs/it-v535b/notes-<版本>.txt`，并在 `docs/release-notes-<版本>.md` 放一个**逐字一致块**（打包后 `-ceq` 全等校验，不用 `-match`）；
2. **一次签名**：定稿后才执行 `scripts/android-ota-publish.ps1`；签名后再改文案 = 作废上一版哈希，必须同步更新 `SHA256SUMS.txt`、批准单、交付文档与台账，成本远高于先定稿；
3. **一次部署**：产物 → 清单顺序上传，只传一次；若必须重传，在 `release-log.md` 记"第 N 次部署 + 被作废的旧哈希"，避免旧哈希残留在文档里；
4. **一次回读**：`curl` 回读线上清单与包，比对 `sha256` 与字节数，并取服务器 `stat` 的 `Change`（不得只用 `Last-Modified`）；
5. **OTA 入口必须禁缓存**：`manifest.json`（及任何"升级判定入口"）响应头加 `Cache-Control: no-cache, must-revalidate`，部署后 `curl -I` 回读确认头生效（v5.3.10 实测该头为空，已列下版 `S-1`）。

**判据**：一版发布只允许出现**一个** manifest 哈希值；文档里若出现两个及以上，必须显式标注哪一个是最终版、其余作废。

## 判"某功能是否实现"：不能只看首条 grep 命中（2026-12-13 立，`§1.2①` 跳板链假阴性）

**事实**：核 `docs/v4-升级设计方案.md §1.2①` 时，我执行 `git grep -E 'proxyjump|jump'`，**只看了首条命中**（`harmony/.../i18n.ets:150` 的占位文案 `如 ssh-jump01`）就判"未落实"。实际 `src-tauri/src/net.rs:1-9` 第一屏就写着「SOCKS5 / HTTP CONNECT 前置代理 + ProxyJump 跳板链」，`jumpChain` 最多 3 级、超限 `jump_chain_overflow` 显式拒绝（`:103`）、链路解析抽到 `xfer_core::resolve_jump_chain`（`:22`）——**后端早已落地，只缺 UI 可视化**。

**规则**
1. **命中数 >1 时必须看全部命中所在的文件，并对可疑项打开函数体/注释头**；只看 `Select-Object -First 1` 等于用"最不相关的一条"下结论；
2. **判"有无实现"要搜 API/类型/字段名，不只搜业务词**（如 `jumpChain`/`resolve_jump_chain`/`ProxyCfg` 比 `跳板`/`jump` 更有判别力）；
3. **反证优先**：若某条判"未落实"，先做一次"它应该在哪里"的定点检查（如 `src-tauri/src/net.rs`）再定稿；
4. 结论措辞分级：`按某搜法未命中` ≠ `未实现`；写清搜法与命中数，便于复核。

同族：「结论前先确认文件职责」「搜法本身是被测工具」「0 违规先问分母」——**都是"搜法/抽样条件未满足就下结论"**。

## 禁止在脚本里 `git add -A` / `git commit -a`：一律显式列路径（2026-12-13 立，当日三形态事故）

**事实（同一天三种形态，全部实际发生）**
1. `scripts/build-v4-local.ps1:102` 源码包步骤 `git add -A` → 一次构建把 **474 项**（其中 docs 取证件 443）塞进**主索引**，并把 602 个取证条目带进 `source.zip`；
2. `scripts/push-release.ps1:198` 发布脚本 `git add -A` → 发生在"要推送"的时刻，会把当时的脏文件（取证日志/`.esshbak`/备份/临时件）一并卷进 `release: vX` 提交；
3. 人工提交时若用 `git add -A`，等于把上述噪音原样带进发布档案。

**规则**
1. **脚本中禁止 `git add -A` / `git add .` / `git commit -a`**；一律 `git add -- <显式路径>`，路径多于 5 个时用**白名单数组**列出，并在提交前打印 `git diff --cached --name-only` 供复核；
2. **只暂存已跟踪文件的改动**用 `git add -u`；**新文件必须点名**；
3. **自动化里再加一道断言**：提交/推送前若 `git status --porcelain` 仍出现未跟踪且未被忽略的文件 → **中止并留痕**（`push-release.ps1` 已按此实现，见 `:202-211`）；
4. **需要"全部内容"的场景**（如源码包）用**临时索引**：`GIT_INDEX_FILE=<tmp>` → `read-tree HEAD` → `add -A` → `write-tree` → `archive` → 清理，**主索引零污染**；并在临时索引里显式剔除取证模式（`*.log`/`*.err`/`*.esshbak`）；
5. 判据：提交后 `git diff --cached --name-only` 为空、`git status` 仅剩白名单；"看起来只加了我的文件"不算。

同族：`产物/归档禁删`、`同一事实一个写入点`、`命令 exit=0 ≠ 产物更新`——**都是"无差别操作把边界抹掉"**。

## 环境变量会被 `credentials` 文件覆盖：验证签名链路必须显式打印实际读取的 Store（2026-12-13 keys 迁移实证）

**事实**：`keys-migrate` 迁移 `keys\` 到 `P:\EasySSH-keys` 后，验证脚本这样写：

```powershell
$env:EASYSSH_KEYSTORE_PATH = 'P:\EasySSH-keys\easyssh-release.jks'   # 先显式设新位置
Get-Content $cred | ForEach-Object { if ($_ -match '^([A-Za-z_]+)=(.*)$') { Set-Item "env:$($Matches[1])" $Matches[2] } }
```

**第二行把 `credentials.txt` 里的 `EASYSSH_KEYSTORE_PATH`（仍指旧 `keys\` 路径）整包导入**，
把第一行设的新值**覆盖回去了** → `signingReport` 报的仍是旧位置，**看起来"验证通过"，实际验的是旧路径**（这一次是运气：旧目录当时还在，所以能读到）。

**规则**
1. **从 credentials 文件导入时，必须排除 `EASYSSH_KEYSTORE_PATH`**（只导口令/别名三项），路径单独显式设置：
   ```powershell
   Get-Content $cred | ForEach-Object {
     if ($_ -match '^([A-Za-z_]+)=(.*)$' -and $Matches[1] -ne 'EASYSSH_KEYSTORE_PATH') { Set-Item "env:$($Matches[1])" $Matches[2] }
   }
   $env:EASYSSH_KEYSTORE_PATH = '<新位置>'
   ```
2. **判据必须是"打印出来的实际 Store"，不是"我设了变量"**：`gradlew signingReport` 输出里的
   `Store:` / `Alias:` / `SHA-256:` 三行才算证据；只贴 `$env:` 的值等于没验。
3. **迁移验证要留"失败那一次"**：本轮记录的 `13:02:44 第一次（被旧 PATH 覆盖，无效）` → `13:03:03 第二次（显式 P:，有效）`
   两行都在报告里——**把坑留在记录里，下一个人就不用再踩**。
4. 同族：`命令 exit=0 ≠ 产物更新`、`读不到 ≠ 不存在`、`代理指标不能替代被测对象`——**"我设了"是代理指标，"打印出来的 Store"才是被测对象。**

## APK 构建不可复现（三次实证的已知特性）：验收不得用"上次的 sha"（2026-12-13 立）

**事实（同一份代码、同一台机、同一天，三次构建三种 sha）**

| 次序 | 产物 sha256（前 8 位） | 构建方式 |
|---|---|---|
| 1 | `4f2170f7…` | `assembleRelease`（12:59 / 13:10 一轮） |
| 2 | `9f13fc90…` | `assembleRelease --rerun-tasks` |
| 3 | `2c89a050…` | 移除 `app\build` 后 `assembleRelease --no-daemon`（等价 clean） |

**三次共同点**：大小恒为 `16,424,347B`、签名证书指纹恒为 `6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`。
**差异来源**：zip 条目时间戳、资源重生成顺序、对齐填充——`clean` 后必然重生成全部资源，**sha 必换**。

**规则**

1. **禁止用"上次构建的 sha256"判断"这次构建对不对"**；也不要把 APK 哈希写进任何"长期基准"（baseline/golden）。
2. **验收只用三样**：①**签名证书指纹**（跨构建稳定，`apksigner verify --print-certs`）②**`versionName`/`versionCode`**（单调可读）③**当次产物的 `SHA256SUMS`**（单次传输校验有效）。
3. **升级/OTA 校验依赖"清单 + 签名"**，不依赖"重跑出同一哈希"；用户在下载页核对的 SHA 是**当次发布那一份**，不是"应该等于某个固定值"。
4. 若要真正可复现：固定 zip 时间戳（`SOURCE_DATE_EPOCH`/`zip -X`）、固定对齐参数、关闭资源随机化——**属技术债，单列、不在发布轮做**（风险大于收益）。
5. 报告措辞分级：`大小一致` ≠ `内容一致`；**size 相同不能当证据**（不同内容同长度完全可能）。

同族：`命令 exit=0 ≠ 产物更新`、`代理指标不能替代被测对象`——**"哈希相同"才是同一份文件，"签名/版本相同"才是同一个产品。**

## 鸿蒙 HAP 发版前必须验签：`profile_type` 必须是 `release`（2026-12-13 立，`S-2`）

**事实（2026-12-13 发现）**：线上 5.3.4 与本地 5.3.10 的 HAP **都是 debug profile**——
`hap-sign-tool verify-app` 打印 `profile type is: debug`，叶子证书 Subject 明写 `CN="<开发者>(...)\\,Development"`，
profile 内含 `device-ids` 白名单 ⇒ **普通设备装不上**。而这条**从 12-10 起一直没被发现**，因为
**发布流程里没有"验签"这一步**（属流程缺失，不是判断失误）。

**为什么"能装上"不能靠推测**：`hdc install` 只能证明"这台（已开调试/在白名单里的）设备能装"；
**`profile.type` 才是"这个包对什么设备有效"的客观声明**。

**规则**

1. **每次鸿蒙发版前必跑**：`powershell -ExecutionPolicy Bypass -File scripts\verify-hap-signature.ps1 -Hap <hap>`
   - 期望输出：**`HAP-SIGN-RESULT=PASS profile_type=release`**
   - 出现 **`FAIL reason=debug_profile`** ⇒ **STOP，不得发布**（不是"标注一下就能发"）。
2. **脚本做了什么**（可复算）：`hap-sign-tool.jar verify-app -outCertChain/-outProfile` → 读 `profile type`
   → `keytool -printcert` 看叶子证书 Subject 是否含 `Development`；两者任一为 debug 即 FAIL。
3. **发布检查单第 6 项**（`DELIVERY.md` §十七）：与 `SITE-DATA-SYNC`、`SUMS` 逐行回读同级，**FAIL 即发布未收口**。
4. **"渠道有内容" ≠ "用户拿到了可用产物"**：本次三件事串成一条链——**下载页死链（指向 404 的 5.2.10）
   ⇒ 用户下不到 ⇒ 没人装 ⇒ 无反馈**；因此"无反馈"只能读作**无样本**，不能读作"没问题"。
5. 同族判据：`产物在本地 ≠ 用户拿得到`、`命令 exit=0 ≠ 产物更新`、`报告成功 ≠ 可复算`——
   **都要求以"下游能不能用"为准，而不是"上游有没有发"。**

## 两个 PowerShell 经典坑（2026-12-13 写验签脚本时踩到，与 `Write-Host ≠ stdout` 同族）

### ① `Start-Process -ArgumentList` 不做引号转义：路径含空格就断成两段

**事实**：调用

```powershell
Start-Process -FilePath 'C:\...\java.exe' -ArgumentList @('-jar', 'C:\Program Files\Huawei\DevEco Studio\sdk\...\hap-sign-tool.jar', 'verify-app', ...)
```

`hap-sign-tool.jar` 的路径含 `Program Files` 空格，`Start-Process` **不会自动加引号**，参数被拆成
`C:\Program` 与 `Files\Huawei\...` 两段 → 工具报 `Param is not trusted` / 找不到文件，**看起来像“工具用错”**。

**规则**：调用外部程序**优先用调用运算符 + 数组参数**（PowerShell 会按元素正确传参）：

```powershell
$args = @('-jar', $jar, 'verify-app', '-inFile', $hapPath)
$out = (& $java @args *>&1 | Out-String)
$rc  = $LASTEXITCODE
```

只有在确实需要 `Start-Process`（要 `-Wait`/重定向/隐藏窗口）时，才对**每个含空格参数**手工加引号，或改用
`-ArgumentList` 传一个已拼好引号的字符串。

### ② `java` / `keytool` 把 warning 写 stderr：`$ErrorActionPreference='Stop'` 下会被当终止错误

**事实**：`java` 打印 `WARN - Missing parameter: outproof`、`keytool` 打印
`Picked up JAVA_TOOL_OPTIONS: ...` —— 这些**都是 stderr**。在 `$ErrorActionPreference='Stop'` 的脚本里，
**任何 stderr 输出都会抛 `NativeCommandError` 终止脚本**，于是“命令其实成功了（`exit=0`）”却被当成失败。

**规则**：调用这类工具时**局部降级**，其余代码仍保持 `Stop`：

```powershell
$prev = $ErrorActionPreference
$ErrorActionPreference = 'Continue'      # 只包住这一次外部调用
try { $text = (& $java @args *>&1 | Out-String); $rc = $LASTEXITCODE }
finally { $ErrorActionPreference = $prev }
```

- **不要全局降**：全局 `Continue` 会把真正的错误一起吞掉；
- **判成功要看 `$LASTEXITCODE` + 输出关键字**（如 `verify: Verify success`），不要只看“没抛异常”；
- 同族：`Write-Host ≠ stdout`（信息流 vs 标准流）、`包装器退出码 ≠ 被测命令退出码`——**都是「流/退出码语义没搞清就下结论」**。

## 读 UTF-8 页面/文件必须显式指定编码：`DownloadString` / `Get-Content -Raw` 默认用系统 ANSI 代码页（2026-12-13 实证，第三次“编码导致”问题）

**事实**：`disable-harmony-ota.ps1` 的回读用
```powershell
$pageTxt = (New-Object System.Net.WebClient).DownloadString('https://easyssh.cn/download.html')
$pageOk  = ($pageTxt -match '签名升级中') -and (-not ($pageTxt -match '/ota/harmony/manifest\.json'))
```
三处改动**全部已生效**（页面确实含「签名升级中」、manifest 已 404、exe 200），但脚本判 `page_ok=False` → 输出 `HARMONY-OTA-DISABLED=FAIL`。
**根因**：`DownloadString` 用系统默认编码（简中 = GBK）解码 UTF-8 页面 → **23,000 字节被解成 19,644 字符**，中文必然匹配不到。
**证据**：同一 URL 用 `DownloadData + [Text.Encoding]::UTF8.GetString($bytes)` 立即得到 `含签名升级中=True`。

**规则**

1. **读网页/文本必须显式 UTF-8**：`DownloadData` + `Encoding::UTF8.GetString`，或 `Get-Content -Encoding UTF8`；
   不要用无编码参数的 `DownloadString` / `Get-Content -Raw`（它们走 ANSI 代码页）。
2. **判据里出现中文时，匹配失败先怀疑编码，再怀疑内容**：对照“字节数 vs 字符数”是否 1:1（本例如 23000B → 19644 chars 即为编码错）。
3. **回读判据要能自证编码正确**：能算长度就算（`bytes.Length` 与预期一致），或先用纯 ASCII 片段（如 `manifest.json`）验通路，再验中文片段。
4. 同族（今天第三例）：DoCert 的 `⇄`(U+21C4) 在 GBK 控制台 `UnicodeEncodeError` 崩在 C2；`check_console_chars.py` 自己用 `✗`(U+2717) 输出而自崩；本条是**读侧**的同一问题——**GBK 环境与 UTF-8 数据混用，表现为“永远匹配不到/直接崩”**。

## Gitee 建仓库：`private` 参数会被忽略（默认私有），必须 PATCH 显式改且要带 `name`（2026-12-13 实证）

**事实**：重建 Gitee 仓库时创建请求带 `private=false`，接口**返回成功但忽略该参数、仓库建成私有** ⇒
所有 Release 附件**匿名下载全 403**（一开始误判为"新库附件还没生效/延迟"）。

**正解**：

```bash
API=https://gitee.com/api/v5/repos/<owner>/<repo>
# 只传 private=false 会报 {"messages":["name is missing"]}
curl -s -X PATCH "$API" -d "access_token=$T" -d "name=<repo>" -d "private=false"
# 判据：读回 repos 的 private 字段（不是创建接口的返回值）
curl -s "$API?access_token=$T" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("private"))'
```

**规则**

1. **创建时传的 `private` 不可信**；建完必须 **`PATCH` 显式改**，且 **`PATCH` 必须带 `name`**（否则 `name is missing`）。
2. **判据是 `GET /repos` 的 `private` 字段** = `false`，不是创建/修改接口的返回值。
3. **验收要看"匿名可下载"**：`curl -I <release asset url>`（不带任何 token）必须 200；403 就说明还是私有，别再猜"延迟"。
4. 同族：`命令 exit=0 ≠ 生效`、`接口返回成功 ≠ 参数被采纳`——**都以"下游匿名能不能用"为终判**。
