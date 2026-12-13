## 零、BOM-GATE（2026-11-26 固化，多次踩坑）

发布链所有含中文的 .ps1 必须带 UTF-8 BOM——Windows PowerShell 5.1 读无 BOM 文件按 ANSI 解码，中文注释/字符串会解析错乱（build-v4-local.ps1 实证）。push-release.ps1 已固化 BOM-GATE（scripts/fix-ps1-bom.ps1 自动修复+校验，不过即终止）；手工创建/编辑 .ps1 后若含中文，务必保存为带 BOM 的 UTF-8。

# EasySSH v4 本机发布流程（Windows / MSVC）

## 📌 版本号三级递进规则（2026-11-16 用户口径，全流程节点必须遵守）

以 v.1.2.3 为例：

1. **一级版本号（major，最高级）**：满足 10 次二级版本号更新才进行升级（minor 满 10 → major+1，minor/patch 归零，如 5.0.10 → 5.1.0、5.10.0 → 6.0.0）
2. **二级版本号（minor，中级）**：满足 10 次三级版本号更新才进行升级（patch 满 10 → minor+1，patch 归零）
3. **三级版本号（patch）**：需求池每 3 个可开发的需求 → 推进一次 patch 升级（release-check.ps1「待开发 ≥3 触发发布」为自动体现）；或用户在会话中指定专门要求发布版本升级。patch 每累计 10 次推动一次 minor 升级

本规则已固化于 `scripts/next-version.ps1`（自动计算）与 `scripts/release-check.ps1`（需求池巡检触发）。
> 适用环境：开发主库在本机（Windows + rustup stable + VS Build Tools MSVC 14.44 + Node.js）。
> **分工（2026-11-02 起）**：开发在本机；la 服务器（la.trae.show）只保留官网站点 + 发布流程数据，负责上线。
> 官网数据交接契约见 `docs/RELEASE-HANDOFF.md`（服务器同路径副本 `/opt/dsh/workspace/RELEASE-HANDOFF.md`）。

## 一、发版前检查清单（按顺序）

1. **改版本号**（唯一来源，两处必须一致）：
   - `src-tauri/tauri.conf.json` → `"version": "4.x.y"`
   - `src-tauri/Cargo.toml` → `version = "4.x.y"`
2. **更新 README.md 的「版本更新历史记录」**：新条目写在最上方（版本号/日期/新增修复内容）。官方规则：忘记更新视为未发版。
   ✅ **自动执行（2026-11-28 起）**：`scripts\prepare-release.ps1 -Version <版本>` 自动从需求池取「已开发未发布」条目生成版本小节并置顶插入（写前自动备份到 `release-backup\`）；如需补充面向用户文案，可用 `-NoteFile <md>` 提供条目行（`- **标题**（R-xxx）：说明`）。此 README 是**官网全部页面数据的权威源**——发版时必须同步一份到服务器（见第五节，push-release 自动完成）。
3. **语法检查**（改过 UI/桥接必做）：
   ```powershell
   node --check ui/renderer.js
   node --check ui/tauri-bridge.js
   node --check ui/assets/i18n.js
   ```
4. **本机功能验收**：`cargo build`（debug）→ 连接真实服务器 → SSH / SFTP（上传下载、右键删除/重命名/新建目录）/ 端口转发 / 主密码 / 设置 各过一遍。
5. **官网静态板块检查**（download.html 等人工维护内容，服务器 `/opt/dsh/workspace/easyssh-site/site/`）：
   - `download.html` 的「v4 全新内核」等功能介绍板块是否与最新版状态一致（板块内**不要写死版本号/文件直链**，动态下载卡会自动更新）
   - `features.html` 功能卡版本号标注（intake 强校验）
     ✅ **自动执行（2026-11-28 起）**：`prepare-release.ps1` 按本次版本条目自动归类写入六分区功能卡（关键词归类，归不进→「升级与维护」），本地根 `features.html` 与 `en\features.html` 同步生成，英文文本走内置术语表机械英译（未覆盖词条以「<中文> (auto)」占位），并强制保证英文页含 `v<版本>` 标注以通过双语强校验
   - `en/features.html` 英文功能卡版本号标注与中文一致（双语同步强校验，见第三节）——同上，由 prepare-release.ps1 自动同步生成
   - `docs-src/*.md` 文档如有变更同步更新
6. **⚠️ 关闭 360 实时防护**（木马查杀 → 实时防护，或右键托盘退出并确认 `360rp/ZhuDongFangYu` 已停）——编译产物未签名，实时扫描会锁住/删除刚生成的 exe/DLL 导致 LNK1104。
   ✅ **自动执行（2026-11-28 起）**：`prepare-release.ps1` 自动检测 `360rp/ZhuDongFangYu` 进程与「360实时防护」服务并尝试关闭（taskkill/Stop-Service）；无管理员权限时输出警告与手动指令但不阻塞，并落 `release-backup\360-killed-<版本>.flag` 状态标记——push-release 成功尾部会自动尝试恢复 360。

## 二、一键构建（本机）

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build-v4-local.ps1
```

脚本自动完成：`cargo build --release` → 收集单文件产物 → 打 zip → 输出 SHA256。

产物（`dist\` 下，官网同步用**官方命名副本**会一并生成）：
| 产物 | 用途 |
|---|---|
| `EasySSH-<版本>-portable.exe` | **单文件版（主发布物）**；运行时在 exe 同目录自动生成 `keys/`、`config.json`、`config.key` |
| `EasySSH-<版本>-win32-x64-portable.zip` | **绿色 zip（官网命名，主发布物之一）**：内含单个 EasySSH.exe（解压即用；WebView2Loader 已静态链接，不携带 dll） |
| `EasySSH-<版本>-update.exe` | **官网命名副本**（在线升级载荷：裸 app exe，升级器免解压直换） |
| （可选）`EasySSH-<版本>-setup.exe` | NSIS 安装版（未纳入本机流程） |

## 三、官网内容更新（发版必做，页面在 la 服务器）

官网 8 个页面的数据来源与更新方式：

| 页面 | 数据来源 | 发版时要做什么 |
|---|---|---|
| `index.html` | 动态读 `site/data/site-data.json`（由主仓 README 生成） | 无需手改（README 同步后自动更新） |
| `changelog.html` | 同上（版本历史全动态） | 无需手改 |
| `download.html` | 动态（下载位/SHA256 来自 sync.js）+ 一处静态 v4 预览版卡片（低频） | 无需手改（预览版卡片仅在发预览版时更新） |
| `features.html` | **静态功能卡 + 版本号标注** | ✅ **自动执行（2026-11-28 起）**：`prepare-release.ps1` 自动把本次版本条目写入对应分区卡片（连接与会话/终端体验/文件传输/网络与转发/密钥与安全/升级与维护）并含 `v<版本>` 标注——**官方发布强校验，缺了直接拦截**；英文页 `en\features.html` 同一次运行内同步生成（术语表机械英译 + 强制 `v<版本>` 标注） |
| `docs.html` | `docs-src/*.md`（develop/faq/user-guide） | 文档有变更时更新对应 md |
| `faq.html` | 同上 | 同上 |
| `contributing.html` / `license.html` / `security.html` / `code-of-conduct.html` | 静态 | 极少变更，发版检查一遍即可 |
| 在线升级 | `sync.js` 用真实主密钥生成 `EasySSH-<ver>-update.exe.enc` + 清单 | 自动（依赖站点 `tools/update-keys.json`，已在服务器） |

**中英双语同步（2026-11-14 起强制）**：官网每个公开页面均有英文版 `/en/<同名>.html`（后台管理 admin/feedback-admin 无英文版）。
- 页面内容变更时，中文版与英文版必须**同一次变更内同步更新**；页头菜单最右侧与页脚版权后的语言切换链接双向存在。
- `features.html` 对应英文版 `en/features.html`（本机维护于 `EasySSH\en\features.html`），发版必须同步携带 `v<版本>` 标注；`push-release.ps1` 交付 `en/features.html` 并做双语版本号一致性校验（中文含新版本号而英文不含 → 直接拦截）。
- `docs/faq` 源 md 变更后，`docs.html` 与 `en/docs.html`、`en/faq.html` 同步更新。
- 动态数据（下载卡片/更新日志等 UI 文案）由 `assets/js/site.js` 按 `<html lang>` 自动双语渲染，无需双份维护；site-data.json 内容本身仍为中文。
- 英文动态数据文件（服务器 `site/assets/data/`，站点源 `EasySSH/site-server/site/assets/data/`）：`site-data.en.json`（全量英文更新日志）与 `en-project.en.json`（英文功能卡/使用说明/tagline），由 `assets/js/site.js` 在英文页自动加载。**README 新增版本更新记录后，必须同步把新条目翻译追加进 `site-data.en.json`（置于数组最上方）**，保持与中文 changelog 同步；漏更时英文页更新日志停留在旧版本。
  ✅ **自动执行（2026-11-28 起）**：`prepare-release.ps1` 自动把本次版本条目英译（术语表+「(auto)」占位兜底）后作为新数组元素（version/date/notes）置于 `site-data.en.json` 版本数组最上方。

## 三、源码压缩包与官网静态板块

**源码压缩包（v4.3.8 起改由本机构建）**：`build-v4-local.ps1` 用 `git archive` 从本地仓库打包（仅已跟踪文件，自动排除 target/dist/tools 密钥/update-keys.json），生成 `dist\EasySSH-<版本>-source.zip`，随交付上传；服务器 `intake-release.sh` 优先落位使用，`sync.js` 见已存在源码包即直接复用（不再从服务器旧树重新打包）。
- 服务器路径：`/opt/dsh/workspace/easyssh-site/site/downloads/EasySSH-<版本>-source.zip`
- 公开下载：`https://easyssh.cn/downloads/EasySSH-<版本>-source.zip`（仅最新版生成，随版本滚动）

**官网静态板块**（人工内容，发布后检查）：`download.html` 的功能介绍板块已改为无版本号硬编码的正式版说明（2026-11 修订），以后不再随版本过时；其他页面数据均由 site-data.json 动态渲染。

## 四、发布到 la 服务器 + 官网上线（对接流程）

**对接契约**：服务器 `easyssh-site/HANDOFF.md`（本地存档 `docs/HANDOFF-server.md`）；接收工具 `tools/intake-release.sh`（存档 `docs/intake-release-server.sh`）。
**双向状态**：开发机写 `/opt/dsh/workspace/incoming/DEV-STATUS.md`；发布机 intake 结果在 `easyssh-site/logs/`。

**一行完成（推荐）**：
```powershell
powershell -ExecutionPolicy Bypass -File scripts\push-release.ps1 -Version <版本号> [-FeaturesHtml <更新后的功能页>]
```

脚本自动：组装契约交付目录（NSIS 安装器/update.exe/portable.exe/官方命名 zip/README.md/features.html）→ 上传 `/opt/dsh/workspace/incoming/v<版本>/` → 远程执行 `intake-release.sh`（完整性强校验 → 产物落位 → features 检查 → sync.js 生成 site-data+SHA256SUMS+加密升级包 → 加密自检 → healthcheck → latestVersion 校验）→ 回写 `DEV-STATUS.md` 与本地 `release-log.md` → **仓库同步**（本机 commit 打 git bundle 上传 → 服务器 `tools/repo-sync.sh` 推送 GitHub main+v4-dev+tag、Gitee main+v4-dev+tag）。
加 `-StageOnly` 只上传暂存不发布（预检模式）。

**git 推送执行方式**：本机只做 commit 并打 git bundle 上传；实际推送由服务器 `tools/repo-sync.sh` 执行（凭据都在服务器：GitHub=`/opt/dsh/home/secrets/.gittoken`，Gitee=`.giteetoken`，Gitee 账号 easyssh）。

**分步手动**（等价）：
1. 上传交付目录到 `/opt/dsh/workspace/incoming/v<版本>/`
2. 服务器执行 `bash /opt/dsh/workspace/easyssh-site/tools/intake-release.sh /opt/dsh/workspace/incoming/v<版本>`
3. 发布即刻生效（2026-11-22 直发 webroot 改造）：intake-release.sh 与 sync.js 的生成物/落位直达 `/www/wwwroot/easyssh.cn`，无 site/ 资源树中转、无定时同步任务；GitHub git push 由本机负责

**features.html 更新责任（开发机）**：✅ **自动执行（2026-11-28 起）**——新版本功能由 `prepare-release.ps1` 自动写入对应分区卡片并带版本号标注；本地 `features.html` 副本经 push-release 默认交付；若人工改过，仍可经 `-FeaturesHtml` 覆盖交付；不交付则要求服务器现有页已含新版本号标注。

## 五、发布后

0.5. **下载白名单自动生效校验（GW-DLWL-20261122，对齐 EasyRDP RELEASE.md 第 9 条）**：
   - `api/download/token.php` 的白名单为**动态扫描 `downloads/` 目录**实现，产物上传即可下载，无需手工维护清单（EasyRDP 曾因静态白名单停在 0.4.1 导致 0.4.2/0.5.0 卡片全部 403「获取失败」的实证，EasySSH 一开始即采用自动扫描方案规避）。
   - 发布后必须校验：`POST /api/download/token.php  body: file=EasySSH-<本次版本>-portable.exe`（form-urlencoded）必须返回 `{"ok":true,"url":"/api/download/file.php?t=..."}`——任一新产物返回非 ok 即发布未完成。
     ✅ **自动执行（2026-11-28 起）**：`scripts\verify-release.ps1 -Version <版本>` 自动完成双产物 token 校验 + 官网版本校验 + changelog 校验，输出 PASS/FAIL 汇总，FAIL exit 1；push-release.ps1 在 repo-sync 完成后自动调用（见「自动化改造记录」）。
   - 前端配套（GW-DLHIDE-20261122）：download.html 四张下载卡片已改为 `data-dlfile` + ticket/token 中转，不暴露真实地址、失败不回退直链；发版时无需改卡片（文件名由 site-data.json 动态渲染）。

0. **v5.1.6 起内置发布回滚机制（防意外）**：
   - `intake-release.sh` 在任何落位动作前，自动把「发布前状态」快照到服务器 `easyssh-site/rollback/snapshot-v<新ver>-<时间戳>/`（含 site-data.json / SHA256SUMS / features.html / en.features.html / README.md / meta，保留最近 5 份）。快照失败不阻断发布（回滚为尽力而为），但会在日志中提示。
   - **一键回滚**（官网指向回旧版，产物文件按版本命名共存于 downloads/，无需移动大文件）：
     ```powershell
     # 开发机一行（推荐，自动留痕 release-log/DEV-STATUS）：
     powershell -ExecutionPolicy Bypass -File scripts\push-release.ps1 -Version 5.1.4 -Rollback
     # 或服务器直接执行（--list 列快照 / --check 预检 dry-run）：
     bash /opt/dsh/workspace/easyssh-site/tools/rollback-release.sh 5.1.4 [--check]
     ```
   - 回滚动作 = 隔离比目标新的 incoming/v*（改名 *-rolledback-<ts>）→ 恢复快照的 features/site 数据 → 重跑 sync.js（以旧版 incoming 重算 latest/清单/加密包，旧 .enc 复用）→ 自检 + latestVersion 校验 → 快照落 ROLLBACK_DONE 标记。
   - 边界：回滚只改官网「指向」（下载位/升级通道/changelog 回到旧版）；已通过在线升级升到新版的用户不受影响（升级器防降级），如需让全体用户退回应发修复版而非反复回滚。快照自 v5.1.6 起生成，更早的发布无快照。
1. **服务器接收区自动清理**：push-release 在 intake 成功后自动执行 `tools/prune-v4-intake.sh`——`EasySSH/dist`、`release` 与 `incoming` 均只保留最新 3 个版本（`incoming/DEV-STATUS.md` 状态日志永远保留）。历史版本文件只保留在：本机 `dist\` 归档 + GitHub/Gitee 已发布的 Release。
1.5. **站点运行日志 181 天轮转**（同一脚本内执行）：`easyssh-site/logs/` 下的 sync.log / deploy.log / feedback-patrol.log 超过 4MB 时自动归档带日期副本（`logs/archive/`，超过 181 天的归档自动删除）并将主日志截断保留最近 2MB。
2. **对接发布执行记录日志（181 天保留）**：每次发布自动在两侧写入执行记录——本机 `release-log.md`（权威源）与服务器 `incoming/DEV-STATUS.md`（镜像，发布机 dsh 可读）；`prune-v4-intake.sh` 与 push-release 均自动清理超过 **181 天（6 个月）** 的旧记录，非记录行（表头等）保留。
3. ~~浏览器验证 https://easyssh.cn 首页版本号、download 下载位、changelog 条目~~ ✅ **自动执行（2026-11-28 起）**：`scripts\verify-release.ps1 -Version <版本>` 自动校验（官网 site-data latestVersion/首页含版本号 + changelog 含新版本 + 双产物下载 token ok:true），push-release.ps1 尾部自动调用，无需人工开浏览器。
4. ~~**发布完再开启 360**~~ ✅ **自动执行（2026-11-28 起）**：push-release.ps1 发布成功尾部自动检测 `release-backup\360-killed-<版本>.flag`（prepare-release 关闭时落标记）并尝试 `Start-Service` 恢复 360；恢复失败时输出手动指令提醒（360 自身守护进程限制，最终确认仍建议看一眼托盘）。误报申诉材料：`docs/360-whitelist-申诉材料.md`；用户指引 `docs/360-用户处理指南.md`。

## 发布会话标准执行顺序（2026-11-28 固化，人工动作全部脚本化）

```powershell
# 1) 发布前内容准备（README 小节 + features 双语卡 + 英文更新日志 + 关 360）：
powershell -ExecutionPolicy Bypass -File scripts\prepare-release.ps1 -Version <版本号> [-NoteFile 发布说明补充.md]
# 2) 本机构建：
powershell -ExecutionPolicy Bypass -File scripts\build-v4-local.ps1
# 3) 发布上线（组装交付 → intake → repo-sync → 尾部自动 verify-release + 自动恢复 360）：
powershell -ExecutionPolicy Bypass -File scripts\push-release.ps1 -Version <版本号>
```
任一步 FAIL 即中止并留痕 release-log.md；verify FAIL 时发布已上线，需人工按提示核对官网。

## 自动化改造记录（2026-11-28）

| 原人工动作 | 自动化实现 | 接入点 |
|---|---|---|
| 手写 README「版本更新历史记录」新版本小节 | `scripts\prepare-release.ps1` ①：从 `reqpool\requirements-pool.json` 取「已开发未发布/待发布」条目（status∈{已开发未发布,待发布} 且无 releaseVersion）按 `### v<版本>（日期）`+条目行生成并置顶插入；写前自动备份 `release-backup\`；可 `-NoteFile` 补充文案 | 发布会话第 1 步 |
| 手写 `features.html` 功能卡（六分区归类+版本标注） | `prepare-release.ps1` ②：关键词归类（连接与会话/终端体验/文件传输/网络与转发/密钥与安全，归不进→升级与维护），追加带 `v<版本>` 功能卡 | 发布会话第 1 步 |
| 手写 `en\features.html` 英文功能卡并保证双语版本号一致 | `prepare-release.ps1` ②：与中文卡同次生成，内置术语表机械英译（SSH/SFTP/端口转发/主密码/升级等），未覆盖词条「<中文> (auto)」占位，强制含 `v<版本>` 通过双语强校验 | 发布会话第 1 步 |
| 手工翻译并追加 `site-data.en.json` 英文更新日志置顶条目 | `prepare-release.ps1` ③：自动英译后置于 notes 数组最上方，同步顶层 version/date | 发布会话第 1 步 |
| 手动关闭 360 实时防护（防 LNK1104） | `prepare-release.ps1` ④：检测 `360rp/ZhuDongFangYu` 进程与「360实时防护」服务并尝试关闭；无权限时告警+手动指令不阻塞；落 `release-backup\360-killed-<版本>.flag` | 发布会话第 1 步 |
| 手动开启 360（发布完） | `push-release.ps1` 尾部第 7 步：检测 flag 自动尝试 Start-Service 恢复，失败输出手动指令 | push-release 成功尾部（自动） |
| 手动浏览器验证首页版本/changelog/下载位 | `scripts\verify-release.ps1`：site-data latestVersion（fallback 首页 HTML）+ changelog + `/api/download/token.php` 双产物 ok:true，PASS/FAIL 汇总，FAIL exit 1 | `push-release.ps1` 尾部第 6 步（repo-sync 完成后自动调用）；也可单独运行 |

约束与边界：需求池仍为**只读权威源**（prepare-release 只读取，不改池状态——池状态收口仍走 pool-update.ps1/人工会话，防止发布中途写池造成状态机混乱）；`prepare-release.ps1` 重复执行有防重护栏（README 已含同版本小节即中止）；`.ps1` 全部 UTF-8 BOM（纳入 BOM-GATE）。

## 六、已知注意事项（勿重蹈）

- 版本号唯一来源是 `tauri.conf.json`/`Cargo.toml`，状态栏经 `get_version` 实时读取。
- `ui/` 前端资源**编译时嵌入 exe**，改完前端必须重新 `cargo build`。
- WebView2 缓存已由自定义 `tauri` 协议 no-cache + 启动层缓存标记根治；升级后 UI 不生效先确认走的是新 exe。
- 本地 debug：`cargo build` + 运行 `C:\temp\e4t3\debug\easyssh.exe`（CARGO_TARGET_DIR=C:\temp\e4t3）。
- 服务器侧交接契约：`docs/RELEASE-HANDOFF.md`（服务器副本 `/opt/dsh/workspace/RELEASE-HANDOFF.md`）。

## 七、easyssh-gateway 网关发版契约（R-20261120-009，2026-11-21 起生效）

网关（`easyssh-gateway/`，独立 Rust 源码库，服务端部署于 easyssh.cn 服务器 127.0.0.1:8443）**无独立版本号，跟随主版本三级递进同节奏发版**。

1. **构建层**：`build-v4-local.ps1` 第 5.6 节自动检测 `easyssh-gateway/Cargo.toml`——存在则 `cargo build --release` 构建网关二进制，并组装部署套件 `dist\easyssh-gateway-<ver>\`（二进制 + `config.toml.template` + `deploy.sh` + `keys.example.php` + `SHA256SUMS`）与 zip `dist\EasySSH-<ver>-gateway-deploy.zip`；目录不存在则跳过（不阻塞客户端构建）。构建前有**脱敏门禁**：网关目录检出私钥真件或 `keys.php` 直接中止。
   ⚠ 网关运行在 Linux 服务器；本机 MSVC 产物为 `.exe`，仅用于流程验证。正式交付需交叉编译（`cargo build --release --target x86_64-unknown-linux-gnu`，产物无后缀），套件二进制名 `easyssh-gateway`——待网关源码落地后定稿构建目标。
2. **源码包层**：`git archive` 源码 zip 自动含已跟踪的 `easyssh-gateway/` 目录（`.gitignore` 仅排除其密钥真件 `keys.php`/`config.toml`/`*.key`/`private/`，不排除源码）。
3. **版本号层**：`next-version.ps1` / `release-check.ps1` 口径不变——网关无独立版本号，网关改动条目按池状态正常计入待开发计数。
4. **发布层**：`push-release.ps1` 交付目录自动并入 `easyssh-gateway-<ver>/` 套件目录（无则跳过）；服务器 `intake-release.sh` 新增 [1.5/5] 网关步骤：**仅落位 + SHA256 校验**——新二进制写入 `/opt/dsh/workspace/easyssh-gateway/releases/v<ver>/`，先快照现行二进制到 `backup/`（保留最近 5 份），**不自动重启网关服务、不动现网 config.toml/nginx 路由**（避免误伤线上 SSH 隧道会话）。更新生效由运维按 `docs/HANDOFF-server.md` 手动执行。
5. **回滚层**：网关二进制单件回退（独立于官网整版回滚）：
   ```bash
   bash /opt/dsh/workspace/easyssh-site/tools/rollback-release.sh gateway --list   # 列 backup/
   bash /opt/dsh/workspace/easyssh-site/tools/rollback-release.sh gateway <版本号> [--check]
   ```
   仅替换现行路径二进制，不重启服务；重启由运维执行。
6. **巡检层**：`release-check.ps1` 按池状态计数，影响面含 `easyssh-gateway/` 的条目自动计入，无需单独分支。
7. **仓库同步层**：`repo-sync.sh` 全量 bundle 推送，网关源码随 `git add -A` 入库后自动同步 GitHub/Gitee。

## 灾备包刷新节点（DR-REFRESH，2026-11-18 新增，与 EasyRDP 项目对齐）

**规则：仅二级版本（Y 位）发布时刷新灾备包；patch（Z 位）发布不刷新。**

- 触发条件：版本号 Y 位递增（如 v5.2.1 → v5.3.0）。patch 跳过。
- 刷新内容：la→sv 热备已每 5 分钟自动同步（easyssh-sync-to-sv.sh），灾备包刷新节点额外要求：
  1. 在 sv 上重建 EasySSH 角色 zip（webroot 全量 + data + keys.php + 安装说明，密码保护）并拉回开发机归档；
  2. 核对 sv nginx/PHP/证书与 la 一致；
  3. 如有新机密（新增 keys.php 字段/API token）同步更新本文档机密清单。
- 应急：生产配置重大变更（新增机密/定时任务/迁移）可手动提前刷新并记录。
---

## 鸿蒙产物随版构建（R-20261202-002 版本跟随制，2026-12-02 起）

桌面版发布时，鸿蒙 HAP 按「版本跟随制」同步出包（versionName=桌面版，versionCode=major×1000000+minor×10000+patch×100+子流水）：

1. 构建签名 HAP（签名配置已固化在 harmony/build-profile.json5）：
   `hvigorw assembleHap --mode module -p product=default --no-daemon`
   （环境：DEVECO_SDK_HOME / JAVA_HOME=jdk21 / hvigor+ohpm+node 在 DevEco Studio tools 下）
2. 产物：`harmony\entry\build\default\outputs\default\entry-default-signed.hap` → 归档 `软件端\v<版本>\产物\`（命名 EasySSH-<ver>-harmony.hap）
3. H2 原生 so（如启用原生 SSH 终端）：`scripts\build-ohos-bridge.ps1`（双架构 aarch64+x86_64，见 docs\H2-NATIVE-BRIDGE-DESIGN.md）
4. 发布前检查：EMU_BOOTSTRAP_TOKEN 常量已移除（ConfigPage.ets，联调后门）+ gw-admin 撤销调试 JWT + known_hosts 校验落地（见 H2 报告 §6）
## 发布渠道口径（LB 2026-12-13 20:14 裁定，覆盖此前的“三处公开发布”）

**LB 原话**（2026-12-13 20:14）：
> **GitHub Deploy key：不做。有问题就按 Gitee 的方法，删已发布重新发布，多的不管。**
> **Gitee：做到删发布重新发布就行，多的不管。**

**因此本项目的对外发布口径为「官网 + Gitee」两处**：

| 渠道 | 是否发布 | 说明 |
|---|---|---|
| **官网（`easyssh.cn`）** | ✅ 必做 | `latestVersion` 回读 + 产物 HEAD 200 + `SHA256SUMS` 逐行回读 |
| **Gitee（`easyssh/EasySSH`）** | ✅ 必做 | Tag 指向 HEAD、Release 挂产物、附件 HEAD 200 |
| **GitHub（`EasySSHCN/easyssh`）** | ❌ **不做**（LB 2026-12-13 20:14 裁定） | 不再等待 deploy key / PAT；不视为发布缺口 |

**处置口径（与 LB 原话一致）**：
- 若发现 **某个 Release 上还有不该有的内容** ⇒ **删掉该 Release + 在干净 tag 上重新发布**，不必询问、不改私有；
- 本次已执行（时间线，两阶段）：
  1) **2026-12-13 13:4x**：删除 **23 个**含泄漏文件的 tag（`v5.0.13`、`v5.1.0~5.1.7`、`v5.2.0~5.2.10`、`v5.3.0/5.3.1/5.3.9`），46 个旧 Release 经复验全部挂在干净 tag 上；新发 `v5.3.10` Release（id `1445678`）。
  2) **2026-12-13 20:3x 按 LB 授权重建 Gitee 仓库**：**历史清零**（单 commit `0329816d3e3bb14ca98ce935c05163982255fceb`，其树 `c40a94a0...` 与发布提交 `68f7103^{tree}` 同值 ⇒ 文件逐字节未变）；**旧 47 个 Release 已随重建移除**，现仅保留 `v5.3.10`（assets=6，四附件 sha256 与 `dist/SHA256SUMS.txt` 全 MATCH）；远端只余 `refs/heads/main` 与 `refs/tags/v5.3.10` 两个 ref。
  3) 重建前的旧库快照（含 `v5.0.11`/`v5.0.12` 等已下架安装包）唯一副本：`B:\EasySSH-archive\release-backup\EasySSH-gitee-mirror-20261213.git`、`EasySSH-gitee-releases-before-delete-*.json`、`EasySSH-gitee-assets-20261213\` —— **该目录禁止删除**。
- **禁止 push 本地分支 `main-legacy`**（= 重建前的旧历史 `68f7103`，仅作回滚参考）。
- **GitHub 侧（2026-12-13 21:0x，LB 指示由项目方处理）**：原仓 `EasySSHCN/easyssh`（public）HEAD `1f5d98ee` 仍托管 `site-server/site/api/feedback/keys.php`、`scripts/.secrets/baidu-push-token.dpapi` 等敏感件。处置过程与结论：
  1) 只删 ref 不够：删 3 分支 + 90 tag 后，旧提交仍可按 SHA 匿名取到泄漏件（`raw/<旧SHA>/keys.php` → 200）⇒ GitHub 对不可达对象保留读权限；
  2) 强推曾被 `pre-receive hook declined` 拒绝——因树内含 **330MB** `docs/it-v535/logcat-live.txt`、**100MB** `tools/ftproot/big100.bin`（超 GitHub 100MB/文件限制）；
  3) 最终按「删库重建」执行（删除前快照：public / stars 2 / forks 0 / issues 0），重建为 public，推干净单 commit `7624a127513da2f775c02beb47fdb8934fc6c336`（树已剔除 >20MB 文件、日志/截图、`release-backup`、`.secrets`、产物目录）+ `tag v5.3.10` + `Release 480429306`（四附件匿名 200，大小与 `dist/SHA256SUMS.txt` 一致）；
  4) **回读判据**：`HEAD=main=tag=v5.3.10=7624a12`；`keys.php`/`dpapi`/`dev-ssh-host-key` 在 main 与旧 SHA 均 **404**（旧 SHA 曾有 200，是 `max-age=300` 的 CDN 缓存，21:11:54 过期后转 404）。
  5) **代价（如实记录）**：删除前未取 GitHub mirror，GitHub 独有 tag 无快照；可替代快照为 `B:\EasySSH-archive\release-backup\git-mirror-20261213-204118.git`（91 tags / 3 branches）。

> **注**：本条只覆盖“对外渠道数量”。**若后续 LB 改变裁定恢复 GitHub**，需同步更新本节并补做“推送 + 删泄漏 tag + 回读 404”三步；在此之前，任何会话不得把“GitHub 未推”当作发布缺口或阻塞项。
