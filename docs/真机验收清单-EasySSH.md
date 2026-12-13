# EasySSH 鸿蒙 · 真机验收清单（发布门禁）

> **定位**：模拟器（x86_64 API 19, hdc 127.0.0.1:5555）已全绿的功能项，真机（aarch64）复验是**最终发布门禁**。
> 模拟器无旋转注入 API、无法安装 aarch64 包、性能数据不代表真机——本清单逐项人工打勾归档后方可发版。
>
> - **版本基线**：cn.easyssh.app `5.2.10` / versionCode `5021000`（勿动）
> - **构建基线**：`hvigorw assembleHap --mode module -p product=default -p buildMode=debug` → `entry/build/default/outputs/default/entry-default-signed.hap`（多 ABI：arm64-v8a + x86_64）
> - **native 产物**：`entry/libs/arm64-v8a/libeasyssh_napi.so`（2.85 MB，russh @ napi-ohos，含 PPK v2/v3 解析与 Argon2id 派生）
> - **网关基线**：https://easyssh.cn（la.trae.show 承载），资源 `ssh-la01` → la.trae.show:4685（hmtest）
> - **known_hosts 基准指纹**：`SHA256:fB2G0hms1n1B0v5YvJqX/MGGrZNQXbP331SrJGgs5Tw`（ED25519，ssh-keyscan 实测）
> - **凭据**：gw-admin（https://easyssh.cn/gw-admin.html）自助签发；长期 Token 有效期 10 分钟～30 天
>
> 收尾轮（2026-12-03）模拟器验收记录见文末附录 A；T2 bootstrap 移除升级路径说明见附录 B。

---

## A. aarch64 so 装机冒烟

- [ ] 真机安装 `entry-default-signed.hap`（bm install），确认自动选择 **arm64-v8a** ABI：
  `bm dump -n cn.easyssh.app` 中 nativeLibraryPath 为 arm64；
- [ ] 冷启动无 so 加载失败（hilog 过滤 `easyssh`/`napi` 无 "dlopen failed"/"so not found"）；
- [ ] 直连页 `sshProbe`/连接 la.trae.show:4685 成功（russh KEX/认证在 aarch64 上正常）；
- [ ] 64KB 页大小内核（部分真机 16K page）下 so 映射无异常（若目标机型为 16K 页需单独回归）。

## B. 双模式连接回归

- [ ] **直连模式**：TerminalPage 直连 `la.trae.show:4685`（hmtest 口令）→ shell 就绪、提示符可见；
- [ ] **网关隧道模式**：`--ps term 1 --ps termMode gateway --ps termToken <gw-admin 现签> --ps termAuto 1`
  或配置页粘贴路径 → 登录换 600s 短期 JWT → WSS 隧道 → loopback russh → shell 就绪；
- [ ] known_hosts：首次连接采集指纹落盘（kh.gw.ssh-la01 / kh.la.trae.show:4685）；
  篡改一位 → HOST_KEY_MISMATCH 红字 MITM 警示且不重连；
- [ ] 断线重连：服务器侧 `pkill -u hmtest sshd` → 退避重连（1/2/4/8/16s，上限 5 次）→ xterm 缓冲保留 +「已重连」绿字。

## C. PPK v2/v3（含 Argon2id）真机专项（本轮重点）

> 模拟器 x86_64 已全绿（PPK v2 AES-256-CBC / v3 Argon2id 解析、口令加密、错误口令拒载）。
> Argon2id 在 aarch64 上的内存分配量、NEON 路径与耗时和 x86_64 差异显著，必须真机复验：

- [ ] **PPK v3（Argon2id）**：口令加密 PPK 粘贴 → 连接成功（logcat/hilog 中 KEY_DECODE 正常）；
- [ ] **PPK v3 错误口令**：拒绝加载并红字（解密校验失败），无 panic；
- [ ] **PPK v2（旧格式）**：回归通过（与 v3 同框选择路径）；
- [ ] **Argon2 耗时基线**：记录真机单次派生耗时（模拟器 x86_64 基线见附录 A-④），>3s 需评估降参或提示文案；
- [ ] **内存**：Argon2 默认参数内存占用（约 16–64 MiB 量级）在目标低端真机无 OOM/kill；
- [ ] **OpenSSH 私钥（ed25519/rsa，非 PPK）**：同框回归（native 自动识别路径）。

## D. SFTP 上传下载真机验证

- [ ] 列目录：`/etc` 列出并显示条目数（竖屏面板 + 横屏抽屉两形态）；
- [ ] 下载：`hostname`（16B）→ `files/sftp/hostname`，字节数一致；
- [ ] 上传：`files/sftp` 本地文件 → 远端 `/tmp/hmtest-upload-test`，服务端 `md5sum` 比对一致
  （自动化链：`--ps termSftpUploadAuto 1`）；
- [ ] 16 MB 大文件单项（上限保护路径）不崩、进度状态正确；
- [ ] 未连接态操作 → 「未连接」红字（sftp.notOpen）。

## E. 四语言真机截图（zh/en/de/fr）

> 语言来源：系统语言（i18n.System.getSystemLanguage，zh/de/fr 前缀匹配，其余回退 en）；
> rawfile Web 层经 UiLangProxy(javaScriptProxy) 同步取同一语言，ArkTS 与 xterm 页文案同语言。

- [ ] **zh**：配置页 / 终端页（横幅+欢迎行）/ SFTP 面板截图；
- [ ] **en**：同上三项（对照消除 en-termform.jpg 标注的 Web 层中文残留——本轮 T1 已清零，附录 A-⑤）；
- [ ] **de**：同上三项（德语变音字符 ä/ö/ü/ß 渲染正常，xterm 字体回退正常）；
- [ ] **fr**：同上三项（法语撇号 ' 与重音字符渲染正常）；
- [ ] 语言切换后冷启动（进程语言缓存 reset）双态文案一致。

## F. 性能基线（真机量化，作发版对照）

- [ ] **终端延迟**：本机按键 → xterm 回显（网关隧道模式，ping 网关 RTT 记入），真机采样 ≥20 次取 p50/p95；
- [ ] **SFTP 吞吐**：1 MB / 16 MB 文件下载耗时（同资源、同网络），记录 MB/s；
- [ ] **冷启动**：图标点击 → 配置页可交互（ms）；
- [ ] **Argon2id 派生耗时**（并入 C 项）；
- [ ] **内存/电量**：连接保持 10 分钟后台/前台 RSS 采样。

## G. 横屏人工项（模拟器无旋转注入 API，转自《真机旋转验收清单-HarmonyOS.md》并新增）

- [ ] 横屏（≥600vp）TerminalPage：网关表单两列网格、xterm 保持 ≥50% 视口（不压扁）；
- [ ] **横屏 SFTP 抽屉（T3 本轮新增）**：连接后状态条出现「SFTP 文件」开关按钮 → 右侧 42% 抽屉浮层打开 →
  列目录/下载/上传在抽屉内完成，**主表单 Scroll 与 xterm 不受挤压、无需先滚动表单**；
- [ ] 转竖屏：抽屉自动收回（isLandscape=false 复位 sftpDrawerOpen），面板回到表单 Scroll 末尾原位；
- [ ] 横屏 ConfigPage 两列表单 + TerminalScreen 顶栏压缩回归；
- [ ] 旋转往返 3 次：SSH 会话保持、xterm 缓冲不丢、抽屉状态不错乱。

---

## 附录 A · 模拟器验收记录（2026-12-03 收尾轮，x86_64 API 19）

| # | 项 | 结果 | 证据 |
|---|---|---|---|
| ① | T2 bm clean 冷启动：配置页**空表单**（无 token/资源预填；网关地址默认 https://easyssh.cn 保留；「从剪贴板粘贴 Token」按钮在位） | ✅ | `docs/harmony-t2-config-fresh-en.png`（注：该轮系统语言已切 en） |
| ② | T2 过期 token「测试连接」→ 网关 401 → 顶部红字引导卡「⚠ Token 已过期或无效」+ gw-admin 直链按钮 + 结果栏 `GATEWAY_AUTH_PLACEHOLDER_DENIED` | ✅ | `docs/harmony-t2-reissue-card.png` |
| ③ | T2 网关侧确认：EMU_BOOTSTRAP_TOKEN（exp=1796239026，已过期）POST /api/auth/login → **HTTP 401**；网关 audit（GET /admin/audit）留痕 `auth_login_failed … "direct token invalid or expired"`（模拟器与宿主 curl 双来源）；长期 token 为**无状态 JWT 验签**，无内存 token 表需清理、无需吊销动作 | ✅ | 服务器回环 `/admin/audit` 输出（本报告正文） |
| ④ | T2 后新签 token（/admin/issue 回环，7200s）走产品路径填表 → 「✔ Login successful: short-term JWT valid for 600s」 | ✅ | `docs/harmony-t1-config-en.png`（含 en 界面） |
| ⑤ | T1 H1 页 en：配置页全英文（Gateway config / Paste token from clipboard / Trusted hosts…） | ✅ | `docs/harmony-t1-config-en.png` |
| ⑥ | T1 H1/H2 Web 层词典 zh 路径：终端页横幅「已连接 · pty/shell 已建立」「[连接中] 隧道 :40059 就绪」「[i] 首次连接：已采集并信任主机指纹…」与 ArkTS 侧同语言 | ✅ | `docs/harmony-t1-terminal-zh-gwtunnel.png` |
| ⑦ | T3/回归：`--ps termSftpAuto 1` 自动列目录 + 下载 `hostname` 16B 落盘 `files/sftp/hostname`（竖屏面板原位） | ✅ | 同上截图（SFTP ✔ 行） |
| ⑧ | 构建：`hvigorw assembleHap`（debug）BUILD SUCCESSFUL，仅既有告警（READ_PASTEBOARD/fill API 兼容提示，均为存量代码） | ✅ | 构建日志 |
| ⑨ | H2 页 en 横幅截图 | ⏳ 归还模拟器后补拍（语言 en 需短暂切换，完成即还原 zh） | — |
| ⑩ | 横屏抽屉交互截图 | ⏳ 真机人工项（模拟器无旋转注入 API，见 §G） | — |

> PPK v2/v3（Argon2id）模拟器验收由 easyssh-sftp-ppk worker 完成（模拟器 x86_64 全绿，见其交付报告）；
> aarch64 复验 = §C，为发布门禁。

## 附录 B · T2 bootstrap 移除升级路径说明

1. **移除内容**：ConfigPage `EMU_BOOTSTRAP_TOKEN` / `EMU_BOOTSTRAP_RESOURCE` 常量与 aboutToAppear 首启预填逻辑
   （R-20261202 联调专用 6h 短期凭据）。移除后冷启动表单为空；网关地址默认值 `https://easyssh.cn` 保留；
   「从剪贴板粘贴 Token」按钮保留（产品功能）。
2. **老用户已存 token 不受影响（确认 ✓）**：
   - 预填逻辑只发生在 `aboutToAppear` 的 **@State 内存赋值**，EMU token **从未写盘**
     （preferences gw.token / Asset `gw.token` 均只在用户显式保存时写入）；
   - 升级安装不清数据：`bm install -r` 保留 preferences 与 Asset；已保存的长期 token（Asset 加密，securestore 读取）
     与 known_hosts 指纹原样可用；
   - 联调机若执行过 `bm clean`：preferences/Asset 已清空，本就回到空表单（与升级路径无关）。
3. **联调路径变化**：模拟器联调不再自带可用 token——需 gw-admin 现签后走「从剪贴板粘贴 Token」产品路径
   （2026-12-03 已实测：/admin/issue 回环签发 → 表单填入 → 登录换 600s 短期 JWT 成功）。
4. **过期 token 用户体验**：无预填后，token 失效仍由 2.1 治理路径承接（红字引导卡 + gw-admin 直链），
   本轮附录 A-② 已回归。
