# EasySSH v5.3.9 排队提醒归并摘要（backlog triage）

- 生成时间：2026-12-12 21:17（Asia/Shanghai）
- 生成方：排队消息清理子代理（backlog-triage），主会话当时占用 CH-B 做 E6 真机验证
- 判读范围（只读）：`coord/inbox/EasySSH.md`（末 80 行）、`reqpool/requirements-pool.json`、`docs/release-verification-matrix-v5.3.9.md`、`DELIVERY.md` 第四/七/八/九/十节标题与结论句、`docs/release-approval-v5.3.9.md`、`docs/it-v535b/*` 证据文件，另对线上 `manifest.json`/APK 头做一次只读复核
- 判定口径：**结论只取文件正文与本次实测读数**；文件里没有的一律写「无留痕」，不推测
- 未动设备、未发广播、未改产品代码、未 commit

---

## 一、已落实（可直接销账）

| # | 主题 | 结论一句 | 证据指针 |
|---|---|---|---|
| 1 | 口令 7→8 位「P0 缺陷」销案 | 已定性为**自动化注入问题、非产品缺陷**：未清空直接追加导致客户端多存 1 字符，服务端收到的一直是 7 位且认证成功 | `docs/release-verification-matrix-v5.3.9.md:45`（secretLen=8 卡点）→ `:50`（`dots=0→dots=7→secretLen=7→[AUTH-ATTEMPT] len=7 ok=True→ESTABLISHED=True`，14:45 与 15:03 两次一致）；`EasySSH/AGENTS.md`「自动化填输入框：注入前必须断言已清空…」；池 `R-20261212-001` detail `2026-12-12 15:03` 段 |
| 2 | E5 四判据（下载 / 通知百分比原文 / TransferService / 双时间戳） | **四项全部取得真机判据**（21:00 窗口） | 下载：`docs/it-v535b/e5c-20261212-205826.log:15-24`（`big100.bin 100.0MB` 行 → 长按菜单「下载到本地」→ `download triggered`）<br>通知原文：`docs/it-v535b/e5c-20261212-205826/notif-keys.txt:132-136`（`android.title=String (EasySSH 传输)` / `android.text=String (↓ big100.bin  1.0MB/100.0MB  1%)` / `android.progress=1` / `android.progressMax=100`）<br>TransferService：同 log `:35` `SERVICE-SEEN TransferService`、`:49` `TransferService=True at 21:00:05.580`<br>双时间戳：同 log `:50-51` `SERVICE gone=21:00:23.194 NOTIF gone=21:00:26.288` → `DELTA=3.09s`；池 `R-20261212-001` 状态已改 **完成发布**（detail `2026-12-12 21:00` 段） |
| 3 | 鸿蒙私钥 DocumentViewPicker（原 4 项未取证之一） | **12:59 真机 PASS**：点「从文件导入」后 dump 出现 `UIExtensionComponent + SheetWrapper` | `docs/release-verification-matrix-v5.3.9.md:15`、`:40`；证据链 `docs/it-v535b/pk-6.json → pk-7.json`、截图 `docs/it-v535b/picker-e6-125915.jpeg`（152,881B@12:59:07）；池 `R-20261212-003` 已改 **完成发布**（detail `2026-12-12 12:59`） |
| 4 | SUMS 可复算 | **本次实算 3/3 全 MATCH**，`SHA256SUMS.txt` 无 BOM、纯文件名、3 行，与批准申请一致 | `EasySSH/dist/release/SHA256SUMS.txt`（289B@13:23:05，首字节 `32 66 37`="2f7" 即无 BOM）；`EasySSH/SHA256SUMS.txt` 同内容同尺寸；本次逐条复算：APK `2f7254d5…b605c8`/16,424,351B、HAP `2881b70b…caf2c2`/10,721,842B、manifest `dc345f28…d9b181`/7,364B 全命中 |
| 5 | 线上 manifest + APK 一致 | **本次线上只读复核一致**：manifest 200/7,364B/`version=5.3.9`/`versionCode=5030900`/`sha256=2f7254d5…b605c8`；APK HEAD 200、`Content-Length=16,424,351` | 本次 `Invoke-WebRequest https://easyssh.cn/ota/android/manifest.json`（21:1x 复核）+ `DELIVERY.md:61`（线上回读记录）+ 本地 `dist\ota\android\manifest.json`（7,364B@13:22:53）与 `dist\release\manifest-android.json` 逐字段相同 |
| 6 | 服务器 Change 时间 | 已留痕：`Change 2026-12-12 15:25:14 +0800`（APK Modify 15:25:04 / manifest Modify 15:25:10） | `DELIVERY.md:60`；旁证：本次线上 APK `Last-Modified: Sat, 12 Dec 2026 07:25:04 GMT`（=15:25:04+08:00，与记录的 APK Modify 完全吻合，说明该头取自内容 Modify 时刻） |
| 7 | 发布流程偏差补记（发布前未递批准请求） | 已补记并结案：仅有 14:59 原则同意、未递「批准发布」请求；LEAD 事后复核线上一致，**不计违规**，后续严格先批再部署 | `coord/inbox/EasySSH.md:169`（2026-12-12 15:40 条，含线上 manifest 200/7,364B、APK 200/16,424,351B、全量下载 sha256 MATCH、`stat Change=15:25:14`） |
| 8 | C-03「是否静默覆盖」语义定性 | 已定性为**设计行为、非缺陷**：仅远端变动即直接采用远端；冲突弹层只在「两端都改过同一 `host:port:user`」时出现 | `DELIVERY.md:65-71`（`Me.ets:932-1022` 合并键 + `updatedAt` + 设备名）；池 `R-20261212-009` detail |

> 说明：第 2 项为**本次新增销账**（池状态 21:01 已回写「完成发布」）；第 3 项在矩阵里已改 PASS，但 `DELIVERY.md` 尚未同步（见第二节 5）。

---

## 二、仍未落实（需要动作）

| # | 主题 | 缺口（事实） | 建议动作（谁做 / 需要什么） |
|---|---|---|---|
| 1 | 鸿蒙 E6 扫码接力**完整链路** | 仅有两段局部判据（`paste-tap len=0`→`apply enter`→`apply fail error=empty`；`chip-tap`→`auth-mode-after=key`）；「输入→`apply ok`→保存→入列表」三轮窗口均未跑通。根因已定性：**uitest 注入受限**——弹层为 `bindContentCover` 模态，`uiInput inputText`/`uiInput text` 会连带关闭弹层（`m2.json/n2.json` 中「扫码接力」与 TextArea 同时消失），且 TextArea 节点不稳定 | 项目侧：改走**真实扫码**（另一台设备/PC 生成 `easyssh://handoff?...` 二维码）或人工点一次；需 **CH-B 窗口（lead 审批）**。池 `R-20261212-002` 保持 `未取证-待补验` |
| 2 | 鸿蒙 C-03 WebDAV **冲突裁决** | 推送/拉取已取证（`PUT 201` 1219B@13:52:50、`GET 200` 455B payload），但**冲突弹层未出现**——单设备只改远端字节命中「仅远端变」分支，构造不出冲突 | 项目侧：**需第二端**（桌面版 EasySSH 或第二台设备）改同一 `host:port:user` 后再拉取；需 CH-B + 桌面/第二设备环境。池 `R-20261212-004` 保持 `未取证-待补验` |
| 3 | E6 新增「从剪贴板粘贴」按钮 | **无留痕**：全仓 `docs/**/*.md` 与 `harmony/**/*.ets` 检索「从剪贴板/剪贴板粘贴」仅命中既有 Token/PPK 粘贴功能（`i18n-rollout-inventory.md:57-91`、`真机验收清单-EasySSH.md:89/107/114`）与 `v5/加密PPK真机回训步骤.md:35`，**没有任何针对接力弹层的「从剪贴板粘贴」立项、设计或实现记录** | 需 LEAD 先决策是否立项（改产品换可自动化取证）；批准后由项目侧实现（TerminalPage/HostEdit 接力弹层 + hilog 探针 + 四语 key），**不需真机通道**即可先落地并跑静态门禁 |
| 4 | 线上 notes 文案 `01:41` vs `12:21` 遗留项 | **仍在线上**：本次线上 manifest 正文同时命中 `NOTES_CONTAINS=01:41`（未命中 `12:21`）；本地 `dist/ota/android/manifest.json` 与 `dist/release/manifest-android.json` 同文本。文档口径：正确值应为 **12:21**（LB 重开时刻），本版**有意不重签**以免破坏已发布哈希链 | 项目侧：下版打包时把该行改为 `2026-12-12 12:21` 并重新签名（`DELIVERY.md:76-77` 已写成下版核对项）；本次不改线上 |
| 5 | 未取证清单三处口径未同步（文档漂移） | `DELIVERY.md:35`（第四节）仍把「鸿蒙私钥 Picker」列为未取证；`docs/release-verification-matrix-v5.3.9.md:30/31`（第三节）仍把安卓 E5 整体列为未取证；而池已把 `R-20261212-001`(E5,21:00) / `R-20261212-003`(Picker,12:59) 置为**完成发布**，矩阵仅在 `:40` 用尾注补了 Picker PASS | 项目侧：出一份「文档对齐」小改动——矩阵第三节按尾巴注收敛为「E6 完整链路 + C-03 + 失败路径真机触发」，`DELIVERY.md:35` 删除 Picker、把 E5 标注为「21:00 已补验 PASS（见 e5c 日志）」。**纯文档，不动产物**（不必重建 APK/HAP、不动 SUMS） |
| 6 | 失败路径可见化（鸿蒙）真机触发 | 代码级通过（`onSftpLocalList`/入队/清屏三处有可见提示 + hilog），**真机未触发**；矩阵 `:17` 标「代码级通过」 | 项目侧：随 E6/C-03 任一窗口顺带触发一次（如断开 mock 服务后列本地/上传），需 CH-B |

> 本轮不列、但仍未闭环的环境类遗留（文件有留痕，非本摘要动作项）：`raw/781bca9/keys/ota-ed25519.key` 仍 200，需平台侧 GC/重建仓库（`DELIVERY.md:31`，LB 权限）。

---

## 三、需 LEAD 决策

1. **E5「完成 3s 自动撤销」的判据容差**：实测 `DELTA=3.09s`，而判据写作「≤3s」（`e5c-20261212-205826.log:51` 原文 `DELTA=3.09s (need <=3s)`）；池已按「与 `NotifyCenter.kt:234-236` postDelayed 3000ms 常数吻合」记为**完成发布**。
   → 请裁定：认此口径（建议把判据写成「≤3s + 150ms 采样/调度容差」并写进矩阵），或回退为未取证。
2. **E6 是否立项「从剪贴板粘贴」按钮**（第二节 3，全仓无留痕）：这是**改产品**以绕开 uitest 注入限制，属于方案层变更，需 LEAD 决定立项/不立项；立项后项目侧可离线先做完，再只花一个 CH-B 窗验收。
3. **文档对齐（第二节 5）是否随本版补发**：仅文档修正、不重建产物；若不补发，则「池=完成发布 / 矩阵=未取证」的双口径会一直并存到 v5.3.10。

---

## 四、口径提醒（供后续复用）

1. **「未取证 ≠ 未实现」**：`未取证` 只表示**没有取得真机判据**（截图/dump/hilog/notif 原文），代码可以已完成且有静态门禁；反之 `PASS` 必须有判据原文可回读。任何把「代码写完/门禁绿」写成「已验证/全量通过」的表述都不成立。
2. **「不降判据」**：判据写 `≤3s` 就是 `≤3s`，写「通知百分比原文」就必须给 `android.text` 原文行；不得用「趋势合理/与代码常数吻合」替代阈值本身，也不得因为窗口紧张、通道关闭、自动化不顺而降低判据——通道状态与实现状态都不是豁免理由（矩阵 `:7` 已把这条写死）。
3. 配套两条操作纪律（本次判读中反复用到）：`clean/dirty/pass/空闲` 类结论必须**当场重采样**；线上「已上线」必须给 **Change 时间或部署日志 + 内容哈希**，`Last-Modified` 只能作辅助。
