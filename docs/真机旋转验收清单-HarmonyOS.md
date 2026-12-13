# EasySSH 鸿蒙 · 真机旋转人工验收清单（W-H1）

**日期**：2026-12-03　**bundle**：cn.easyssh.app 5.2.10（5021000）
**对应改动**：module.json5 `orientation: auto_rotation`；ConfigPage mediaquery(min-width 600vp) 双列表单；TerminalScreen/TerminalPage 横屏顶栏压缩；rawfile nterm/terminal xterm fit addon + ResizeObserver。

> ⚠️ 模拟器（x86_64 API 19, hdc 127.0.0.1:5555）无旋转注入 API、uitest 无法 resize 模拟器窗口——断点重算验证方式为 DevEco 浮动模拟器窗口手动拖拽边缘。**真机旋转必须人工验收**，本清单逐项打勾归档。

## 1. 竖屏 ↔ 横屏往返：不闪退 / 不重载 / 不丢状态
- [ ] 配置态：竖屏填入 网关地址/Token/资源 ID → 旋转 → 表单输入保留 → 转回竖屏 → 数据仍在（mediaquery 只切 isWide 条件渲染分支，@State 不重建）
- [ ] 终端态（已连接）：旋转 → WSS 会话保持、xterm 缓冲不丢（xterm 实例存活于 Web 页面，旋转不重载 ArkWeb）、终端输出继续滚动
- [ ] H2 直连页（aa start --ps term 1）：旋转 → SSH 会话保持、状态条不重置
- [ ] token 失效红条 / OTP 高亮：旋转后标记仍在（preferences 持久化）

## 2. 两断点布局正确渲染，无溢出 / 遮挡
- [ ] 竖屏（<600vp）：ConfigPage 单列堆叠；TerminalScreen 顶栏 46vp、按钮字号 12；H2 网关表单 5 行单列
- [ ] 横屏（≥600vp）：ConfigPage 两列网格（左=地址/认证/凭据，右=资源/操作/结果）；TerminalScreen 顶栏 36vp、字号 11；H2 网关表单两列
- [ ] xterm 容器横屏占满剩余高度；xterm 列数随宽度增加（addon-fit 生效或手动测列 fallback）；状态条收窄（#bar 26px→22px）

## 3. 软键盘弹出时输入行可见
- [ ] ConfigPage Token/资源 ID 聚焦 → 键盘弹出 → 输入框可见（ArkUI 默认键盘避让）
- [ ] 终端态/H2 页 xterm 聚焦 → 键盘弹出 → 终端提示符/输入行不被遮挡（ArkWeb 默认避让；ResizeObserver 重算 xterm 行数）

## 4. 安全区四边不遮挡交互元素
- [ ] 竖屏：状态栏/挖孔不遮挡 ConfigPage 标题与顶栏（ArkUI 默认避让安全区）
- [ ] 横屏：左右挖孔/圆角不遮挡顶栏按钮与表单（默认安全区留白生效；若被遮挡需补 expandSafeArea/padding——截图确认后处置）

## 5. 横竖屏截屏归档
- [ ] 竖屏 ConfigPage 截图：`docs/harmony-rotate-portrait-config.jpeg`
- [ ] 横屏 ConfigPage（两列）截图：`docs/harmony-rotate-landscape-config.jpeg`
- [ ] 竖屏终端态截图：`docs/harmony-rotate-portrait-terminal.jpeg`
- [ ] 横屏终端态（顶栏压缩 + xterm 满高）截图：`docs/harmony-rotate-landscape-terminal.jpeg`

## 模拟器验证记录（自动化部分）
- [x] hilog 断点日志：`easyssh-config` / `easyssh-index` / `easyssh-h2term` TAG 输出 `bp[init|change] wide/landscape=… display=WxH density=…`（DevEco 模拟器窗口拖拽 resize 时 change 触发）
- [x] 构建装机：hvigorw assembleHap SUCCESSFUL + hdc app install + aa start 启动截屏（见会话报告）
- [ ] 真机旋转：人工按上述 5 项验收（无注入 API，如实手工执行）
