# 鸿蒙侧收口清单（2026-12-11 21:20）

> C-01 / C-02 已全绿，本表列**剩余待验项**与优先级。真机窗口建议一律 8–10 分钟短窗。

## 已闭环（真机 PASS，有证据）

| 项 | 判据 | 证据 |
|---|---|---|
| C-01① 无 16MB 上限 | `sftp dl enqueue id=1` 且进度越过 16,777,216B | c01-task2.jpeg |
| C-01② 进度真实 | 任务卡 `56% → 77%`（77.5MB） | c01-task2.jpeg / c01-paused.jpeg |
| C-01③ 暂停冻结 | 点暂停后字节停住、按钮变「继续」 | c01-paused.jpeg |
| C-01④ 续传到 100% | `100% · 100.0MB/100.0MB` | c01-done.jpeg / c01-resumed.jpeg |
| C-01⑤ 上传 524,288B | 删远端→上传→重建 524288B/mtime 21:03:15 + `bytes=524288` 日志 | c01-upload-evidence.txt、c01-upload-ok.jpeg |
| C-02 保存 | 安全页「已设置 · 已解锁」 | v1.json |
| C-02 跨进程持久化 | 锁定→force-stop→冷启「已设置 · 未解锁」 | v3.jpeg、u4.json |
| C-02 解锁 | 填当前主密码→保存→「已设置 · 已解锁」 | v5.json、c02-unlocked.jpeg |

## 待验（按优先级）

| 优先级 | 项 | 需要窗口 | 判据（可判定） | 现状 |
|---|---|---|---|---|
| **P0** | **E5 通知 + 6.4.6 后台长时任务** | 5min | ①首启弹通知授权且可允许 ②通知栏出现进度文案 ③HOME 后 hilog `bg task started (DATA_TRANSFER)` ④完成 3 秒后通知消失 | 代码完成，HAP `10,639,717B@21:11`（F-28/F-29 修复版）；**从未验过** |
| **P1** | **E6 扫码接力（鸿蒙版）** | 3min | 顶栏 ⛶ → 粘 `easyssh://handoff?...` → 解析出 `name user@host:port` → 保存后主机编辑页预填 | 代码完成，UI 已验证可弹层；解析/保存未验 |
| **P1** | **C-03 WebDAV 冲突裁决** | 6min | PC wsgidav:8899 → 推送 → 改主机名 → 拉取 → 冲突弹层出现且凭据不丢 | 代码完成，从未验 |
| P2 | 5.5.2 伪语言截图 | 4min | 切 English(XA) 后逐页截图，无截断/溢出/硬编码中文 | 资源已生成（312/484 keys），未截图 |
| P2 | E9 桌面快连 | 3min | 长按图标出现 ≤4 个会话，点任一进终端 | **仅安卓实现**，鸿蒙侧未做 |

## 窗口执行建议

1. 三个窗口各做一件（5 / 3 / 6 分钟），不混做——混做是本晚"跑满窗口只完成一项"的主因；
2. 每个窗口开始前先 `probe`（dump 当前布局），坐标不要复用上一窗；
3. 任何点击后**只看 hilog 判定是否生效**（`sftp dl`/`bg task`/`notification`），不看界面；
4. 收尾固定三步：`aa force-stop` → `bm clean -c` / `-d` → **保留 APP**，再 `fport rm`。

## 已知坑位（均已修，写进 AGENTS.md）

F-19 设置主密码按钮不触发（改 Row.onClick）｜F-21 默认路径 `/etc` 不可读｜F-22 16MB 上限未接线｜F-24 弹层 Back 断连｜F-25 传输任务区不刷新（@State 快照）｜**F-26 解锁框绑 mpwOld 而校验 mpwNew → 解锁永远失败**｜**F-27 列本地 mkdirSync 抛 File exists 中断 → 上传入口不可用**｜F-28 `backgroundModes` 缺失致 bgMode invalid｜F-29 通知授权未请求/请求过早（须在 onWindowStageCreate 延后 1.5s）。

## 缺陷闭环矩阵 F-26 ~ F-32（2026-12-11 22:26 更新）

| 缺陷 | 级别 | 现象 | 根因 | 修复 | 真机验证 |
|---|---|---|---|---|---|
| **F-26** | major | 主密码「解锁」永远失败 | 解锁弹框首框绑 `mpwOld`，而 `mpwSave()` 校验 `mpwNew` | 旧密码框仅 change 模式显示 | ✅ PASS（v5.json + c02-unlocked.jpeg） |
| **F-27** | major | 「列本地」恒 0 → 上传入口不可用 | `onSftpLocalList()` 的 `mkdirSync` 在目录已存在时抛 `File exists`，被外层 catch 后整个列目录中断 | mkdir 单独 try/catch，不阻断 `listFileSync` | ✅ PASS（`sftp local list: 1 file(s)` + 上传 524288B/mtime） |
| **EasySSH-F-28** | major | 后台长时任务启动失败 | `module.json5` ability 缺 `backgroundModes` → `9800005 bgMode invalid` | 加 `["dataTransfer","audioPlayback"]` | ✅ PASS（`bg task started (DATA_TRANSFER)`） |
| **EasySSH-F-29** | major | 通知全部被静默丢弃 | 从未请求通知授权 → `1600004 Notification disabled` | `requestEnableNotification` | ✅ PASS（授权弹窗 + 35% 进度通知） |
| **F-30 变体** | major | 通知授权请求报 IPC 失败 | 在 `onCreate` 调授权接口过早 | 移到 `onWindowStageCreate` + 1.5s 延迟 | ✅ PASS（e5-allow.jpeg） |
| **F-31** | major | ⌘ 命令面板点不开 | 入口写成 `Text('⌘').onClick` | `Row{Text}.onClick` 容器化 | ✅ PASS（面板 7 条命令渲染） |
| **F-32** | major | 命令面板「清屏」无效 | `window.__ntermTerm` 从未赋值 → `reset()` 静默失效；兜底把 ANSI 发给远端 shell | index.html 暴露 `window.__ntermTerm = term`；改用 `t.clear()`，删除远端 ANSI 兜底 | ✅ **PASS**（22:32 复验：横幅消失仅剩提示符，会话仍连接） |

**共性教训（已写入 AGENTS.md 自查清单）**：F-26 / F-27 / F-32 均属「UI 有入口、点击不报错、功能静默失效」——任何交互入口自测必须回答「点击后有没有可观测状态变化」。
