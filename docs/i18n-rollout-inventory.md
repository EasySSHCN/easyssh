# EasySSH harmony 存量文案 i18n 化推广 · 文案清单与实施记录

> worker: easyssh-i18n-rollout（GLM-5.3-Flash）· 2026-12-03
> 工程：EasySSH/harmony（cn.easyssh.app 5.2.10/5021000，版本/签名未动）
> 基建：entry/src/main/ets/common/i18n.ets（zh/en/de/fr，t(key) + 新增 tf(key, string[])）

## 1. 扫描范围与统计

| 文件 | 扫描命中（含注释） | UI 文案条数（去重前） | 处理 |
|---|---|---|---|
| pages/TerminalPage.ets | 54 | 44 | 全部替换为 t()/tf() |
| pages/ConfigPage.ets | 43 | 40 | 全部替换为 t()/tf() |
| gateway/GatewayApi.ets | 15 | 15 | 源头翻译（hintFor/login/listResources） |
| gateway/GatewayBridge.ets | 11 | 11 | 源头翻译（notify/fire 消息构造点） |
| pages/Index.ets | 10 | 8 | 全部替换（任务书外发现，属"全工程推广"纳入） |
| entryability/EntryAbility.ets | 0 | 0 | 仅注释含中文，无 UI 文案 |
| common/securestore.ets / pages/PocPage.ets | 0 | 0 | 无 UI 文案 |

- 新增词条键（四语言）：**110 键**（含 sftp.lsOkStatus/kh.saved/kh.noneFirst/term.reconnectManualHint），外加前置 worker 的 sftp/kh 17 键既有保留。
- 动态拼接文案 → tf(key, [params])，位置占位 {0}..{n}。
- 日志（hilog）与注释保持中文/英文原样（非 UI）。

## 2. 键位设计

前缀：`common.*`（跨页共用）、`term.*`（终端页）、`cfg.*`（配置页）、`gw.*`（网关 Api/Bridge/页面共用）、`kh.saved|kh.noneFirst`（known_hosts 提示）、`index.*`（双态壳）、`sftp.*`（SFTP 面板，含前置 worker 既有键）。

同文案跨文件复用同一键：如 `common.manualClosed`（TerminalPage×4 处 + GatewayBridge）、`gw.tokenInvalidHint`（TerminalPage/GatewayBridge/Index）、`gw.otpRequiredFull`（GatewayApi.hintFor + ConfigPage OTP 高亮）。

## 3. 文案明细（原文 → key）

### TerminalPage.ets
| 原文（改前） | key |
|---|---|
| 网关配置缺失：地址/Token/资源 ID 需完整 | gw.cfgMissing |
| 网关隧道 {rid}（动态） | gw.tunnelConnecting |
| 主机为空 | term.hostEmpty |
| 已手动断开 | common.manualClosed |
| 隧道 :{port} 就绪 · russh 认证 {user}（动态） | term.tunnelReady |
| Token 已过期或无效——请到 gw-admin 重新签发后更新配置 | gw.tokenInvalidHint |
| 网关要求 OTP：请回配置页填写后重试 | gw.otpRequiredShort |
| 网关连接失败，{ms}ms 后重试（{n}/{max}）（动态） | gw.retryIn |
| 网关不可达：已重试 {n}/{max} 次，停止重连（动态） | gw.unreachableExhausted |
| 连接断开（{why}）· {sec}s 后自动重连 第 {n}/{max} 次（动态） | term.reconnectIn |
| 自动重连失败（已试 {max} 次）：{why}（动态） | term.reconnectFailed |
| — 服务恢复后请手动重连（sftp-ppk worker 追加句） | term.reconnectManualHint |
| 待连接（H2 直连模式） | term.readyDirect |
| 待连接（H2 网关隧道模式） | term.readyGateway |
| known_hosts 已存：{fp}（动态） | kh.saved |
| known_hosts 无记录：首次连接将采集并信任 | kh.noneFirst |
| 连接中 {msg} …（动态） | term.connecting |
| 已连接 · 网关隧道 {rid} · shell 就绪（动态） | term.connectedGw |
| 已连接 · shell 就绪 | term.connectedDirect |
| 重连尝试失败（继续退避）：{msg}（动态） | term.reconnectAttemptFail |
| 已重连（第 {n} 次）· shell 已重建（动态） | term.reconnected |
| 已断开 / 已断开：{why}（动态） | term.disconnected / term.disconnectedWhy |
| 错误：{msg}（动态） | term.error |
| ✔ 已从剪贴板填入密钥（{n} 字符，识别为 {kind}）（动态） | term.pastedKey |
| ✘ 剪贴板为空或非文本 | common.clipEmpty |
| ✘ 读剪贴板失败: {msg}（动态） | common.clipReadFail |
| SFTP ✔ {path} · {n} 条（动态） | sftp.lsOkStatus |
| 连接方式 / 直连 / 网关隧道 | term.connMode / term.direct / term.gatewayTunnel |
| 认证方式 / 口令 / 私钥 | common.authMethod / term.password / term.privateKey |
| 主机 / 端口 / 用户 / 密码 / 口令短语 | term.host / term.port / term.user / term.passLabel / term.passphrase |
| 可选 | common.optional |
| 粘贴 PuTTY PPK（v2/v3…）内容 / 粘贴 OpenSSH 私钥（ed25519/rsa） | term.pastePpkPh / term.pasteOpensshPh（sftp-ppk worker 已代替换） |
| 从剪贴板粘贴 PPK/私钥（动态） | term.pasteClipKey |
| 指纹 / SHA256:…（留空=首次采集并信任） | term.fingerprint / term.fpPlaceholder |
| 网关地址 / 资源 ID / SSH 用户 / SSH 密码 | gw.baseLabel / cfg.resourceLabelFull / term.sshUser / term.sshPass |
| 断开 / 连接（状态条按钮） | common.disconnect / common.connect |

### ConfigPage.ets
| 原文（改前） | key |
|---|---|
| ✘ 无法打开浏览器，请手动访问：{url}（动态） | cfg.openBrowserFail |
| …正在登录网关 / …登录并拉取资源列表 | cfg.loggingIn / cfg.loginFetch |
| ✔ 登录成功，但网关未返回任何资源 | cfg.loginNoResources |
| ✔ 登录成功，共 {n} 个资源，点击选用（动态） | cfg.loginResources |
| ✔ 已从剪贴板填入 Token（{n} 字符）（动态） | cfg.pastedToken |
| ✘ 剪贴板为空或非文本 / ✘ 读剪贴板失败: {msg} | common.clipEmpty / common.clipReadFail |
| ✘ 请填写资源 ID（gw-admin 签发结果中的 resource_id） | cfg.needResourceId |
| ✘ 请填写 Token（gw-admin 签发） | cfg.needToken |
| ✘ 请填写用户名 | cfg.needUsername |
| 已选资源：{id}（动态） | cfg.pickedResource |
| EasySSH · 网关配置 | cfg.title |
| 壳内终端经 easyssh.cn 网关 WSS 隧道连接 SSH 资源；凭据在官网服务台 gw-admin 自助签发 | cfg.subtitle |
| 网关地址 | gw.baseLabel |
| 认证方式 | common.authMethod |
| Token (JWT)（生产推荐）/ 账号密码（仅 dev 网关） | cfg.authTokenBtn / cfg.authUserpassBtn |
| Token（gw-admin「签发 token」结果） | cfg.tokenLabel |
| 粘贴签发的 Token (JWT) | cfg.tokenPlaceholder |
| 从剪贴板粘贴 Token | cfg.pasteTokenBtn |
| Token 有效期以 gw-admin 签发时选择为准…（长句） | cfg.tokenTtlNote |
| 用户名 / 仅 dev_mode 网关放行 / 密码 / 可选 | cfg.usernameLabel / cfg.usernamePh / cfg.passwordLabel / common.optional |
| OTP 动态码（可选，dev 网关开启二次认证时必填）/ 6 位动态码 | cfg.otpLabel / cfg.otpPlaceholder |
| 网关要求 OTP 二次认证：请填写 6 位动态码后重试 | gw.otpRequiredFull |
| 资源 ID（resource_id）/ 如 ssh-jump01 | cfg.resourceLabelFull / cfg.resourcePh |
| 获取列表 / 测试连接 / 保存并进入终端 | cfg.fetchListBtn / cfg.testConnBtn / cfg.saveBtn |
| 说明：网关 TLS 由系统证书库校验…（长句） | cfg.tlsNote |
| ⚠ Token 已过期或无效 | cfg.reissueTitle |
| 当前保存的长期 Token 已被网关拒绝…（长句） | cfg.reissueBody |
| 打开 gw-admin 重新签发 / 知道了 | cfg.reissueBtn / common.gotIt |

### Index.ets
| 原文 | key |
|---|---|
| EasySSH 终端 | index.title |
| 重连 / 断开 / 配置 | common.reconnect / common.disconnect / common.configBtn |
| Token 已过期或无效——请到 gw-admin 重新签发后更新配置 | gw.tokenInvalidHint |
| 网关要求 OTP 二次认证——请回配置页填写 6 位动态码 | index.otpBanner |
| 重新签发 | common.reissueBtn |

### GatewayApi.ets（源头翻译：字符串经 LoginOutcome.message → 页面渲染）
| 原文 | key |
|---|---|
| 网关要求 OTP 二次认证：请填写 6 位动态码后重试 | gw.otpRequiredFull |
| 账号密码登录未开放：生产网关请在官网服务台 gw-admin 签发 Token… | gw.hintAuthPlaceholderDenied |
| 认证失败：请检查 Token 或账号密码（HTTP 401/403） | gw.hintAuthFailed |
| 资源不存在：请确认资源 ID 与网关侧注册一致（HTTP 404） | gw.hintResourceNotFound |
| 网关连接失败：请检查网关地址/端口/网络 | gw.hintUnreachable |
| 网关未知错误：请查看网关服务端日志 | gw.hintUnknown |
| （地址无效）后缀 | gw.invalidAddrSuffix |
| 登录成功 / 登录成功：短期 JWT 有效 {n}s（动态） | gw.loginOk / gw.loginOkTtl |
| 登录响应缺少 token 字段 | gw.loginNoTokenField |
| 网关地址无效 | gw.invalidAddr |
| 资源列表请求失败（HTTP {code}）（动态） | gw.resListHttp |
| 资源列表拉取失败: {msg}（动态） | gw.resListFail |

### GatewayBridge.ets（源头翻译：字符串经 notify() → __gwState → xterm 页 + fire() → ArkTS 页）
| 原文 | key |
|---|---|
| 已手动断开 | common.manualClosed |
| 网关不可达：已重试 {n}/{max} 次，停止重连（{why}）（动态） | gw.unreachableExhaustedWhy |
| 尝试 {n}/{max}（动态） | gw.attempt |
| Token 已过期或无效——…（同上共用） | gw.tokenInvalidHint |
| 网关要求 OTP 二次认证：请回配置页填写 6 位动态码 | gw.otpRequiredCfg |
| 网关不可达（scheduleRetry reason 实参） | gw.reasonUnreachable |
| 配置缺失：请先在配置页保存网关参数 | gw.cfgMissingSave |
| 资源 ID 未配置 | gw.resourceMissing |
| 连接失败: {msg} / connect 异常: {msg}（动态） | gw.connectFail / gw.connectException |

## 4. tf() 设计说明（ArkTS 严格模式适配）

初版 tf(key, Record<string, string|number>) 命名占位在 hvigor（ArkTS 严格模式）下全部报
arkts-no-untyped-obj-literals（对象字面量不接受上下文类型推断）。改为 **tf(key: string, params: string[])**
+ 模板位置占位 {0}..{n}（数组字面量合法）。全部 25 处调用点同步改写；数字参数 String() 显式转换。

## 5. 四语言验证（T3）

- 手段：设置应用 UI 自动化（uitest dumpLayout + uiInput click/swipe）切换系统语言（persist.global.locale），
  `aa force-stop` 后重启 App 使 detectLang 重新读取（i18n.ets 语言按进程缓存，为既有设计）。
- 术语：SSH 领域规范——connect/disconnect/reconnect（Verbinden/Trennen/Neu verbinden；Connexion/Déconnexion/Reconnecter）、
  tunnel（Tunnel/tunnel passerelle）、credential（Anmeldedaten/identifiants）、fingerprint（Fingerprint/empreinte）、
  token 直用英文、passphrase（Passphrase/phrase secrète）。
- 截图（EasySSH/docs/i18n-screens/）：
  - zh-config.jpg / zh-term.jpg（恢复 zh 后：配置页 + 终端态）
  - en-term.jpg（终端态：顶栏/红条横幅/状态条/Reissue 全英文，GatewayBridge→xterm 双消费者同源英文）
  - en-config.jpg（配置页：引导卡/表单/按钮全英文；英译文较长按钮省略号截断为正常 UI 行为）
  - en-termform.jpg（终端直连表单：全部表单标签/占位/known_hosts 提示英文，含真实指纹 kh.saved 英文渲染）
- en 模式残留检查：**ArkTS 层零中文残留、零 key 字面量**；唯一中文为 rawfile/nterm Web 层横幅
  （"H2 直连模式 · 等待连接指令"等）——属另一体系，本轮约定勿动，记录为下一轮。
- de/fr：**本模拟器镜像系统语言清单仅含 简体/繁体中文、English、藏文、维吾尔文**（设置→添加语言
  列表不可滚动、无德语法语），系统级切换不可行。de/fr 词条已全部就位且与 en 走同一代码路径
  （仅字典不同），译文已按 SSH 术语人工核对；截图待在带全语言包的镜像上补验（遗留项）。

## 6. 并行协作记录

- easyssh-sftp-ppk（同页并行）：我方仅动字符串字面量与词条；其 PPK placeholder 两处与
  "自动重连失败…"行由其自行替换为 t()/tf()（双方无冲突）；其 i18n.ets 追加 5 个 sftp.* 键在四 Dict 末尾，未重排。
- 我方代修其两处编译错误：`fileIo.readdirSync`（API 不存在）→ `fileIo.listFileSync` + 显式 `string[]` 类型
  （TerminalPage onSftpLocalList，修复 arkts-no-any-unknown 连带错误）。
- 模拟器与 easyrdp-p45ux/easyrdp-engine-enh 三线排队共用；结束时系统语言已恢复 zh-Hans-CN。

## 7. 遗留项

1. **rawfile Web 层 i18n（下一轮）**：rawfile/nterm/index.html 与 rawfile/terminal/index.html 的页内
   中文横幅/提示（xterm 页），属 Web 层另一文案体系，需独立方案（页面语言跟随或桥传参）。
2. **de/fr 系统级截图补验**：换带全语言包的 OpenHarmony 镜像（或模拟器系统镜像升级）后按 T3 流程补。
3. ConfigPage EMU_BOOTSTRAP 调试凭据（原worker注释：首个正式发布前移除）——非本轮范围。
4. i18n.ets 语言按进程缓存，运行中切系统语言需重启 App 生效（既有设计，未改动）。
