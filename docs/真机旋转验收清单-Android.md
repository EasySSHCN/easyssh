# EasySSH Android 真机旋转验收清单（W-A1 · 横竖屏自适应）

> 日期：2026-12-03　执行者：android-tauri-rotate
> 对应改动：`src-tauri/gen/android/app/src/main/AndroidManifest.xml` 主 Activity `configChanges` 15 项全集 + `ui/` WebUI 双断点响应式（600/900 + orientation）+ `ui/js/mobile-viewport.js` 键盘高度修正。
>
> ⚠️ **本清单需真机执行**：当前模拟器为 x86_64 API 19（hdc 127.0.0.1:5555），无法安装 aarch64 APK，且无旋转注入 API；旋转行为仅能真机验证。断点布局已用桌面浏览器 DevTools 设备模拟（375x812 竖屏 / 844x390 横屏 / 1280 宽）截图验收（`%TEMP%\rotate-verify\`）。

## 前置

- 真机（aarch64，Android 8+），安装 `EasySSH\src-tauri\gen\android\app\build\outputs\apk\debug\app-debug.apk`
- 系统设置：开发者选项「不锁定屏幕」关闭自动旋转锁（下拉快捷面板旋转开关打开）

## 验收 5 条

### 1. 竖屏↔横屏往返：不闪退、不重载、不丢状态
- [ ] 建立一条 SSH 连接进入终端，执行 `top` 保持滚动输出
- [ ] 竖屏 → 横屏 → 竖屏往返 3 次
- [ ] 预期：Activity 不重建（无启动闪屏）、终端缓冲与滚动输出保持、连接不断、标签页保持
- [ ] Manifest 依据：`configChanges` 含 `orientation|screenSize|screenLayout|smallestScreenSize|density`，旋转走 `onConfigurationChanged`，WebView 不销毁

### 2. 断点布局正确渲染
- [ ] 竖屏（约 360-430dp 宽）：左侧连接列表折叠为顶部横向 chips 抽屉（可点 `#sidebarToggle` 细条收起/展开），无横向页面溢出
- [ ] 横屏（600-900dp）：会话列表窄栏（约 200px）+ 内容宽栏双栏；字号紧凑
- [ ] 平板横屏（>900dp）：桌面布局与改动前一致（无规则追加）
- [ ] SFTP 页文件表、传输列表容器横向可滚动，无截断

### 3. 软键盘不遮挡输入行
- [ ] 终端内点击输入，软键盘弹出
- [ ] 预期：终端区高度收缩至 `visualViewport.height`（`mobile-viewport.js` 生效），光标行/最近输出行可见
- [ ] 连接表单（主机/端口/密码）聚焦时输入框不被键盘盖住
- [ ] 键盘收起后终端区恢复满高

### 4. 安全区四边不遮挡交互元素
- [ ] 挖孔屏/全面屏真机：竖屏下顶部状态栏区域不遮工具栏按钮
- [ ] 横屏下左右刘海/挖孔不遮会话 chips 与终端内容（viewport `viewport-fit=cover` 生效，必要时配合 env(safe-area-inset) 后续增强）
- [ ] 手势条区域不遮底部状态栏文字

### 5. 深浅色跟随
- [ ] 系统切深色：旋转前后 UI 主题一致（`uiMode` 在 configChanges 内，不重建不闪变）
- [ ] 系统切浅色：终端区保持深底（`--color-bg-terminal` 独立通道），UI 翻浅色
- [ ] 旋转过程中主题无白闪/黑闪

## 记录

| 条目 | 结果 | 备注 |
|---|---|---|
| 1 往返不丢状态 | ☐ | |
| 2 断点布局 | ☐ | |
| 3 键盘避让 | ☐ | |
| 4 安全区 | ☐ | |
| 5 深浅色 | ☐ | |
