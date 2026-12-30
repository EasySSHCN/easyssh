# EasySSH M0 基线核查：统一 mobile 清单/签名发布链 + HarmonyOS OTA 现状（2026-12-19）

- 角色：M0 基线核查子代理（只读）。
- 范围：`EasySSH/` 内 OTA 发布脚本、签名/公钥常量、HarmonyOS OTA 代码与构建配置、官网下载页源码、`DELIVERY.md`/`RELEASE.md`/`docs/it-v535b/harmony-ota-disabled-20261213.md` 及设计文档（`docs/六项目手机端OTA方案-20261219.md` §2/§6、`docs/ota-plan-easyssh-easyrdp-20261219.md` §2）。
- 方法：只读源码/脚本/文档/本地文本快照；**未**构建、未连设备、未联网回读、未读取或打印私钥/凭据内容。
- 重要限定：本报告涉及“线上现状”的结论只引用仓内**既有留痕/本地快照**（2026-12-13 的停用记录、本地 `dist/ota/harmony/manifest.json`、`docs/it-v535b/manifest-live-final.json`、设计文档 2026-12-19 的调研记录），**不是本次线上回读结果**；本次没有做任何外呼验证。

---

## 一、结论速览

| 项 | 结论 |
|---|---|
| 现有 `/ota/android`、`/ota/harmony` | 均为**扁平 7 字段清单、签名内嵌**（`signature` 字段），不是 §2 要求的 `easymobile-ota-v1` + 分离 `.sig` |
| 两套移动协议 | 并不“完全一致”：Android 为 `ESSH-ANDROID-OTA-MANIFEST-SIG-V1` + `apkUrl`；Harmony 为 `ESSH-OTA-MANIFEST-V1` + `url`；共享同一把 Ed25519 发布钥与同一套纯 PowerShell 实现（脚本头注释 `harmony-ota-publish.ps1:6` 的“完全一致”表述与实现不符） |
| 发布脚本边界 | 两个 publish 脚本**只生成发布物并打印上传指引**，不执行上传、不执行线上回读；真正改服务器的只有 `disable-harmony-ota.ps1`（`-Apply`） |
| `/ota/mobile` | 仓内（EasySSH 全部源码/脚本/文档，排除构建/依赖目录）**0 命中**；尚未实现统一 mobile 清单 |
| HarmonyOS OTA | 代码链路存在：默认清单 `https://easyssh.cn/ota/harmony/manifest.json`（`Me.ets:37`），拉清单→Ed25519 验签→versionCode 单调→下载→流式 SHA-256→展示 `hdc install -r` 指引；**无自动检查**（仅两处按钮 `Me.ets:2653,2827`）；**无 `updateManager`/`checkAppUpdate`/`showUpdateDialog`/AppGallery 接入**（harmony 源码 0 命中） |
| Harmony 发布资格 | `harmony/build-profile.json5:9` 为 `debugKey`，签名材料指向本机 `~/.ohos` 调试证书/profile（`:8-13`）；线上 `/ota/harmony/manifest.json` 已按 2026-12-13 记录移入 `disabled/` 对外 404（`docs/it-v535b/harmony-ota-disabled-20261213.md:1-7`） |
| 版本基线 | Harmony `cn.easyssh.app` / `5.3.10` / `5031000`（`harmony/AppScope/app.json5:3,5,6`）；Android `5.3.10` / `5031000`、minSdk 26（`android/app/build.gradle.kts:16-19`） |
| 当前清单缺口 | 现有清单无 `abi`/`minSdk`/`channel`/`minVersion`/`rolloutPercent`/`publishedAt`/`size`/平台与 appId；客户端无 ABI/minSdk 选择、无灰度、无签名校验前的原始字节验签 |

---

## 二、现状证据表（文件:行号）

### 2.1 签名/发布链（脚本与公钥常量）

| 检查项 | 证据（`EasySSH/` 下相对路径:行号） |
|---|---|
| Android 待签名规范化消息 | `scripts/android-ota-publish.ps1:20-31, 299-309`：`ESSH-ANDROID-OTA-MANIFEST-SIG-V1` + `version/versionCode/apkUrl/sha256/notes/releaseDate`，每行 `\n` 结尾，UTF-8 无 BOM；notes 单行转义（`\`→`\\`、LF→`\n`、丢 CR） |
| Android 清单字段/输出 | `scripts/android-ota-publish.ps1:522-533`：`version, versionCode, apkUrl, sha256, notes, releaseDate, signature`（signature=64B Ed25519 base64），`ConvertTo-Json`，UTF-8 无 BOM 写 `manifest.json`；复制 APK 到 OutDir（`:536-539`） |
| Harmony 待签名规范化消息 | `scripts/harmony-ota-publish.ps1:17-26, 272-281`：`ESSH-OTA-MANIFEST-V1` + `version/versionCode/url/sha256/notes/releaseDate`；字段名 `url`（非 `apkUrl`） |
| Harmony 清单字段/输出 | `scripts/harmony-ota-publish.ps1:460-471`：与 Android 同构但用 `url`；签名内嵌 `signature`；UTF-8 无 BOM |
| 签名算法与实现 | 纯 PowerShell（`System.Numerics.BigInteger`）Ed25519：`android-ota-publish.ps1:238-282` / `harmony-ota-publish.ps1:224-269`（SHA-512 种子展开、scalar mult、编码点；签/验）；两侧各自一份实现（非共享库） |
| 签名密钥来源 | `-KeyFile` > 环境变量 `EASYSSH_OTA_KEY_FILE`；**仓库内不记录实际路径**（`android-ota-publish.ps1:320-326`、`harmony-ota-publish.ps1:292-298`；`docs/release-signing-requirements.md:5,14,22`）。私钥文件格式：首个非 `#` 注释行 = base64(32B seed)（`android-ota-publish.ps1:328-341`、`harmony-ota-publish.ps1:300-312`）。本报告不读取/不复述私钥路径与内容 |
| 同一把发布钥/公钥常量 | 双端内嵌公钥常量相同：`crates/easyssh-android/src/ota.rs:54`、`crates/easyssh-ohos/src/ota.rs:84`（指纹 `949e8a21…` / SHA-256(公钥) 见 `DELIVERY.md:15`、`crates/easyssh-ohos/src/ota.rs:77-80` 注释）；自检要求双端逐字符一致且与私钥导出公钥一致（`scripts/ota-embedded-pubkey-selftest.ps1:66-98`） |
| 自检/定标 | Android 脚本 `-SelfTest`：RFC 8032 TEST1/2 + 篡改拒绝 + 与 Rust `ota_canon` 跨实现定标向量（`android-ota-publish.ps1:351-411`）；Harmony `-SelfTest`：RFC 8032 TEST1/2 + 篡改拒绝（`harmony-ota-publish.ps1:321-350`）；公钥闭环自检（`ota-embedded-pubkey-selftest.ps1:1-147`，从 `android-ota-publish.ps1` 抽取函数段作为单一实现点 `:35-52`） |
| Rust 侧协议/校验 | Harmony：`crates/easyssh-ohos/src/ota.rs:69,97-143,180-190`（验签前先解析 JSON、再按规范化消息验签）；版本单调 `:219-266`；Android：`crates/easyssh-android/src/ota_canon.rs:31,70-82,133+`（协议常量、规范化消息、notes 转义） |
| 生成期本地回读 | 两脚本写盘后回读 `manifest.json` 重新验签 + 重算输出包 SHA-256 比对（`android-ota-publish.ps1:541-549`、`harmony-ota-publish.ps1:479-487`）；签名后另有自验（`android-ota-publish.ps1:518`、`harmony-ota-publish.ps1:456`） |
| 发布顺序（脚本层） | 脚本只在打印的上传指引里写“先传包/建议 manifest 最后上传”（`android-ota-publish.ps1:575-586`、`harmony-ota-publish.ps1:513-523`）；脚本本身**不执行上传**，也无服务端回读门禁 |
| 缓存/回读门禁 | 仓内无 nginx/部署配置为 `/ota/*/manifest.json` 设置 `Cache-Control`（`*.conf` 搜索 0 命中）；`DELIVERY.md:240` 明确记载：`Cache-Control` 头当前为空，列为 `S-1` 下版必修；`DELIVERY.md:230-243` 发布收尾清单含 webroot 同步、SHA256SUMS、缓存头、HAP 验签（`S-2`） |
| 停用/恢复脚本 | `scripts/disable-harmony-ota.ps1`：`-WhatIfOnly` 默认（`:45-57`）；`-Apply` 时备份并移走 `/ota/harmony/manifest.json`（`:75`）、改 `download.html` 的鸿蒙行（`:91-96`）、备份页面后回传（`:99-101`）、写停用留痕（`:106-128`）；回读 404 + 页面 UTF-8 解码匹配 + Windows exe 200（`:130-144`）；回滚只自动还原 manifest，页面需手工拷回备份（`:66-72`）。脚本含默认 SSH 参数与密钥路径（`:34-36`），属敏感运维路径，本报告不复述，后续应改为参数/环境注入 |
| 发布件验签门禁（Harmony） | `scripts/verify-hap-signature.ps1`：输出 `HAP-SIGN-RESULT=PASS profile_type=release` 才算通过；`PASS-DEBUG` / `FAIL reason=debug_profile` 均为不可发布（`:8,88-95`）；发布清单第 6 项（`DELIVERY.md:241`） |

### 2.2 官网/发布文档中的 `/ota/android`、`/ota/harmony`、`/ota/mobile`

| 检查项 | 证据 |
|---|---|
| 官网页源码（移动端下载区） | `site-server/site/download.html:90-107`：Android 行提供“检查更新（OTA 清单 manifest.json）”指向 `/ota/android/manifest.json`（`:97`），备选直链 `EasySSH-android-5.3.10.apk`（`:98`）；HarmonyOS 行已改为“暂不提供下载（签名升级中）”+ 原因说明（`:104-107`） |
| 官网英文页 | `site-server/site/en/download.html:95,136` 只提 OTA 验签与 `downloads/SHA256SUMS`，无 `/ota/android` 或 `/ota/harmony` 直链（搜索命中 0） |
| 部署路径 | `DELIVERY.md:66-71`：生产 `/www/wwwroot/easyssh.cn/ota/android/`（旧 manifest 备份 `manifest.json.bak-<ts>`），服务器 `stat Change` 留痕；`docs/it-v535b/harmony-ota-disabled-20261213.md:5`：`/ota/harmony/manifest.json` 移入 `ota/harmony/disabled/` 后对外 404 |
| 线上回读（历史留痕） | 设计文档 `docs/ota-plan-easyssh-easyrdp-20261219.md:42,46`：2026-12-19 调研时 `/ota/android/manifest.json` 为 5.3.10；`/ota/harmony/manifest.json` 为 404、官网鸿蒙行“签名升级中”；**本次未复测** |
| 本地清单快照结构 | `docs/it-v535b/manifest-live-final.json:1-9`（Android 线上快照，7 字段，`apkUrl` + 内嵌 `signature`）；`dist/ota/harmony/manifest.json`（本地，仍为 `5.3.4 / 5030400`、`url` 指向 `entry-default-signed.hap`、内嵌 `signature`，未随 5.3.10 更新）；`dist/ota/android/` 仅见旧 APK 文件，无本地 `manifest.json`（本轮核对） |
| 发布顺序/回读口径 | `docs/ota-plan-easyssh-easyrdp-20261219.md:21-26`、`docs/六项目手机端OTA方案-20261219.md:26-30`：先传包并回读 SHA/大小，再传清单与 `.sig`；清单 `Cache-Control: no-cache`；`DELIVERY.md:240-243` 要求一次发版只留一个升级入口哈希、取服务器 `stat Change` 不得只看 `Last-Modified`；`AGENTS.md:231-245` 的“一次签名/一次部署/一次回读”原则 |
| `/ota/mobile` | `EasySSH` 全目录（排除 `build/target/node_modules/.git` 等）搜索 `/ota/mobile|easymobile-ota`：**0 命中**（搜索范围：ps1/md/json/json5/ets/kt/rs/js/html/sh）；仅工作区级设计文档有定义（`docs/六项目手机端OTA方案-20261219.md:25-28,76`；`docs/ota-plan-easyssh-easyrdp-20261219.md:21-27`） |
| 版本门禁脚本 | `scripts/verify-version-l3.ps1:207-209` 仅校验线上 `/ota/android/manifest.json` 的 `version` 等于 `VERSION`；无 Harmony / mobile 清单校验 |

### 2.3 HarmonyOS OTA 代码与构建配置

| 检查项 | 证据 |
|---|---|
| 默认清单地址 | `harmony/entry/src/main/ets/pages/Me.ets:37`：`https://easyssh.cn/ota/harmony/manifest.json`；可从 preferences `me.ota.url` 覆盖（`:250, 1217-1234, 2629-2633`） |
| 清单模型/解析 | `crates/easyssh-ohos/src/ota.rs:97-118`：`version, versionCode, url, sha256, notes, releaseDate, signature`（`serde` 忽略未知字段，`:138-143` 注释称允许附加 size/minSdk 等扩展字段，但**当前结构未消费**） |
| 验签 | `ota.rs:180-190`：`ed25519_dalek` 对 `canonical_message()` 验签；`signature` 必须 base64 64B；缺签/非法 → `OTA_VERIFY`（`:146-158`）；内嵌公钥非空时忽略调用方传入的 `pubkeyB64`（`:521-532`；`Me.ets:1249-1251` 仍把用户填的联调公钥传给 Rust） |
| 版本判断/防降级 | `ota.rs:219-266`：`versionCode` 优先（双方 >0），否则版本名点分比较；严格递增，否则 `OTA_VERSION` 拒绝；`ota_check` 在验签后调用（`:534-537`）。ArkTS 通过 `bundleManager.getBundleInfoForSelfSync` 实读当前 versionName/versionCode（`Me.ets:1194-1215`） |
| 下载/SHA/文件安全 | `ota.rs:371-456`：流式下载到 `{filesDir}/ota/`，写 `.part`，边下边算 SHA-256，大小写归一比对，失败清理 `.part` 与半成品；上限 512MB（`:88-89`）；文件名净化防穿越（`:270-299`） |
| 清单大小限制 | `ota.rs:87, 333-353`：清单响应 ≤1MB；清单大小只用于 URL 装载，未把清单里的 `size` 当校验字段（当前 schema 也无 `size`）；UI 的 size 来自 HEAD（`:355-364, 538-539`，失败为 0 不阻断） |
| 自动检查 | **无**：`Me.ets` 仅 `aboutToAppear()` 调 `loadAll()` 与取版本（`:206-214`），`checkUpdate()` 只被两个按钮 `onClick` 调用（`:2653, 2827`）；无启动延迟检查/定时器/每日检查设置项 |
| 安装闭环 | 下载完成后生成 `hdc install -r "<path>"` 命令并提供复制，弹安装指引对话框（`Me.ets:1299-1302, 1310-1322, 2744-2799`）；注释自述“应用市场上架后改为市场更新”（`:1189-1190`） |
| `updateManager`/AppGallery | 在 `harmony/` 下（排除 build/oh_modules 等）搜索 `updateManager|checkAppUpdate|showUpdateDialog|AppGallery`：**0 命中**；全仓无 `ohos.permission.INSTALL_BUNDLE` 等安装权限 |
| 自动检查/手动入口文案 | 关于页有“检查更新”按钮（`Me.ets:2819-2828`）；OTA 服务面板有清单地址/联调公钥输入与保存/检查按钮（`:2626-2668`）；默认清单用户可改 |
| 版本/包名 | `harmony/AppScope/app.json5:3,5,6`：`bundleName=cn.easyssh.app`、`versionCode=5031000`、`versionName=5.3.10` |
| 签名/profile 现状 | `harmony/build-profile.json5:3-16`：`signingConfigs[0]` `type=HarmonyOS`、`keyAlias=debugKey`、`signAlg=SHA256withECDSA`，`certpath/profile/storeFile` 指向本机 `~/.ohos` 调试材料（`:8,11,13` 仅引用），`keyPassword/storePassword` 以非明文编码字段入仓（`:10,14`，本报告不复述；属凭据暴露风险）；`:18-25` product 兼容/目标 SDK `5.1.1(19)`；`:27-34` 仅定义 buildMode debug/release 名称，未配置 release 签名材料 |
| Harmony 现有发布受阻口径 | `docs/it-v535b/harmony-ota-disabled-20261213.md:1-16`：HAP 为 debug profile（叶子证书含 `,Development`，profile 带 `device-ids` 白名单）→ 普通设备装不上；线上 manifest 已移入 `disabled/` 对外 404；恢复条件=正式 release 证书 + 发布型 `.p7b` → 重签 → `verify-hap-signature.ps1` 输出 `PASS profile_type=release`；已装 debug 签名用户需先卸载再装 release 版 |
| `DELIVERY.md` 口径 | `DELIVERY.md:60-65`：本版 Harmony HAP 为 debug 构建 + 用户目录调试证书签名，仅 `-unsigned-cert` 侧载验证，不进 OTA 清单/市场；`dist/ota/harmony/manifest.json` 保持 5.3.4 不变；`:54` HAP 9,446,314B `buildMode=release`、`debug=false` 但未签名测试证书，仅侧载；`:241` HAP 发布前必须 `profile_type=release` |
| `RELEASE.md` 口径 | `RELEASE.md:201-210`：鸿蒙 HAP 随桌面版“版本跟随制”构建，签名配置固化在 `harmony/build-profile.json5`，产物 `harmony/entry/build/default/outputs/default/entry-default-signed.hap`；`RELEASE.md:211-223`：对外渠道=官网+Gitee 两处，GitHub 不做（LB 2026-12-13 20:14 裁定） |
| `DELIVERY.md` 签名/证书现状 | `DELIVERY.md:14`：Android 签名证书指纹 `6616979d…c475`（release，alias `easyssh-release`）；`DELIVERY.md:28-32`：OTA Ed25519 已轮换（新公钥指纹 `949e8a210e041e46`，旧钥作废），旧客户端无法 OTA 自修复；`android/app/build.gradle.kts:35-44,53-58,74`：release 缺 keystore 默认回落 debug，除非设置 `RELEASE_SIGNING_REQUIRED`（`docs/release-signing-requirements.md:39-50` 已要求正式链禁止回落） |

### 2.4 排除项（我查了但未发现/已排除的方向）

1. **没有 `/ota/mobile` 实现**：在 EasySSH 全目录按文件名/内容搜索 `/ota/mobile`、`easymobile-ota` 均为 0 命中（搜索范围见 §2.2；排除设计文档外部引用）。
2. **没有 HarmonyOS `updateManager` 接入**：`harmony/` 下匹配 `updateManager|checkAppUpdate|showUpdateDialog|AppGallery` 0 命中。
3. **没有 HarmonyOS 自动更新检查**：`Me.ets` 中 `checkUpdate()` 仅有 2 处调用，均为按钮 `onClick`（`:2653, 2827`）；`aboutToAppear()`（`:206-214`）仅加载偏好与版本，无定时器。
4. **publish 脚本不执行上传**：`android-ota-publish.ps1` / `harmony-ota-publish.ps1` 仅有 `Write-Host` 上传指引（`:575-586` / `:513-523`），无 `scp`/`ssh`/`curl` 调用；真正远程变更只在 `disable-harmony-ota.ps1`。
5. **仓内没有 OTA 清单禁缓存配置**：`*.conf` 搜索 `ota/` 与 `Cache-Control.*no-cache` 0 命中；`DELIVERY.md:240` 确认该响应头为空。
6. **没有 JSON 原始字节分离签名**：现有两端签名均覆盖“规范化字符串”（脚本/`ota_canon.rs`/`ota.rs`），不是对 `manifest.json` 原始字节签名，也没有 `.sig` 文件。
7. **本次未做线上回读/未连设备/未构建**：所有“当前线上 404”结论来自 `docs/it-v535b/harmony-ota-disabled-20261213.md` 与设计文档 2026-12-19 的既有记录，不构成本次实测结论。

---

## 三、已实现 / 缺口 / 风险

### 3.1 已实现（可复用）

- **Ed25519 签验完整闭环**：纯 PowerShell 实现（RFC 8032 向量 + 篡改拒绝 + 与 Rust 跨实现定标），发布脚本生成时自验 + 落盘回读验签 + 输出包 SHA-256 复核（`android-ota-publish.ps1:351-411,511-549`；`harmony-ota-publish.ps1:321-350,449-487`）。
- **双端同钥、同算法**：Android/Harmony 内嵌公钥逐字符一致（`ota-embedded-pubkey-selftest.ps1:66-98`），公钥指纹口径统一（SHA-256(pubkey) 前 16 hex）。
- **客户端防回放**：Harmony 验签后强制 `versionCode` 严格递增（`ota.rs:253-266, 537`），且下载采用 `.part` + 流式 SHA-256 + 失败清理（`:371-456`）。
- **Harmony 包分发兜底已按裁定下线**：debug profile 不对外，页面文案+manifest 404+留痕脚本化（`disable-harmony-ota.ps1`、`docs/it-v535b/harmony-ota-disabled-20261213.md`）。
- **发布收尾清单已有硬门禁**：缓存头、HAP `profile_type=release`、SHA256SUMS 逐行回读、webroot site-data 同步（`DELIVERY.md:230-243`）。

### 3.2 缺口

1. **无统一 `easymobile-ota-v1` 清单**：无 `schema/generatedAt/platforms`，无 `appId/abi/minSdk(api)/channel/minVersion/rolloutPercent/publishedAt/size`；也无 `platforms.android`/`platforms.harmony` 双平台聚合与 beta/stable。
2. **无分离 `.sig` 签名**：当前签名内嵌在清单 JSON 中且覆盖规范化字段串；新规范要求对清单**原始字节**做 Ed25519 签名并单独发布 `manifest.json.sig`，客户端需**先验签再解析 JSON**。
3. **无统一 mobile 签名发布脚本/发布回读门禁**：现有两脚本只生成文件并打印指引，不负责上传顺序、`Cache-Control`、`.sig`、上传后逐项回读，也不检查 Harmony `profile_type=release`。
4. **客户端不支持新 schema**：Harmony 只认扁平 7 字段清单；无 ABI/minSdk/channel/minVersion/rolloutPercent 过滤；无灰度桶；无 `size` 校验；无自动检查/频率设置；无 `beta` 开关。
5. **Harmony 安装闭环不成立**：仅展示 `hdc install -r`（仅测试用途），不是用户可用的发布安装路径；无上架、无 `updateManager`；LB 2026-12-19 已拍板“上架延后，首版走应用内检查自有清单 → 官网/系统确认侧载”（`docs/六项目手机端OTA方案-20261219.md:77`）。
6. **Harmony 正式签名缺失**：`build-profile.json5:9` 仍 `debugKey`；虽 `DELIVERY.md:54` 称 5.3.10 HAP 为 `buildMode=release`，但签名仍调试证书/profile，无 release profile；本地 `dist/ota/harmony/manifest.json` 仍 5.3.4。
7. **官网未接入 mobile 清单**：`download.html` 只有 `/ota/android/manifest.json`（`:97`），无 `/ota/mobile` 链接；无 Harmony 可下载正式包。
8. **发布/回读脚本缺口**：`verify-version-l3.ps1:207-209` 只查 `/ota/android/manifest.json`；无 mobile 清单 `.sig`/哈希/缓存头/包下载回读门禁。
9. **凭据/路径治理**：`harmony/build-profile.json5:10,14` 含口令编码字段入仓；`disable-harmony-ota.ps1:34-36` 硬编码默认 SSH 主机/密钥路径。脚本 `Resolve-KeyPath` 有重复分支（`android-ota-publish.ps1:322-324`、`harmony-ota-publish.ps1:294-296`），无功能影响但应清理。

### 3.3 风险

| 风险 | 说明/依据 |
|---|---|
| R1 协议/文档漂移 | `harmony-ota-publish.ps1:6` 写“与安卓端完全一致”，实际字段名与协议常量不同（`android:apkUrl/ESSH-ANDROID-...` vs `harmony:url/ESSH-...`），`ota.rs:3` 也写“逐字段同构”。误按注释改一端会导致另一端 `OTA_SIG` 全拒 |
| R2 旧客户端兼容 | 现有客户端只认 `/ota/android|harmony/manifest.json` 扁平格式；切到 `/ota/mobile/manifest.json` 必须保留旧入口至少 2 个版本（设计文档 `ota-plan-easyssh-easyrdp-20261219.md:21,61`），否则存量用户更新中断 |
| R3 清单可被用户改写地址 | Harmony `Me.ets` 允许用户改 `me.ota.url`（`:250, 1217-1234, 2629-2633`），且 Rust 只校验 `http(s)`（`ota.rs:502-507`）。虽然内嵌公钥验签可防伪造，但会造成“检查失败”且无官方源保护；正式版应锁定官方 HTTPS 地址（beta 用隐藏开关） |
| R4 明文/可逆口令入仓 | `harmony/build-profile.json5:10,14` 的 `keyPassword/storePassword` 字段可直接生成签名，等同签名材料暴露；同时调试 cert/profile/store 路径在本机用户目录（`:8,11,13`） |
| R5 无自动检查与“已是最新”误判 | 当前仅手动检查；新实现需保证“检查失败不得显示已是最新”（设计文档 §2.3），且自动检查默认每天一次、可关闭/改频率（LB 2026-12-19 拍板，`docs/六项目手机端OTA方案-20261219.md:79`） |
| R6 发布时序竞态 | 旧脚本只有指引、无强制顺序；若先传 manifest 再传包或重签文案，会出现清单与包不匹配（`AGENTS.md:231-245` v5.3.10 三签事故教训）；新流程必须“包→.sig→manifest（临时文件+原子 rename）→全量回读”，且 `notes` 一次定稿 |
| R7 签名覆盖范围变更 | 新 schema 用原始字节签名，旧客户端无法验签新清单；新客户端需双读；不能把 `.sig` 放到清单内部（会破坏原始字节） |
| R8 Harmony debug→release 不可覆盖 | `docs/it-v535b/harmony-ota-disabled-20261213.md:12-16`：已装 debug 签名用户必须先卸载再装 release 版，恢复 OTA 时需发布说明引导 |
| R9 缓存头缺失 | `/ota/*/manifest.json` 当前无 `Cache-Control: no-cache, must-revalidate`（`DELIVERY.md:240` S-1），存在 CDN/浏览器缓存旧清单窗口 |
| R10 版本号同源 | Android/Harmony `versionCode` 都是 `5031000`（各自 app 内合法），但统一 mobile 清单按平台分 `appId`+`versionCode`，需防止跨平台串用；发布脚本应交叉校验 `version/versionCode` 与构建源文件一致（现有脚本已从 gradle/app.json5 读取默认值：`android-ota-publish.ps1:456-486`、`harmony-ota-publish.ps1:394-424`） |
| R11 Harmony 缺正式包时发布假成功 | `harmony-ota-publish.ps1` 只校验 `.hap` 扩展名与存在性（`:386-391`），不校验签名/profile；必须在发布链前串 `verify-hap-signature.ps1`，否则会生成可签名但不可安装的清单 |

---

## 四、建议的最小改动清单与文件边界（设计阶段，不实施）

> 原则：先把“清单 schema + 签名工具 + 发布/回读门禁”做对（Phase 1），再改客户端；任何一步不改线上入口，直到新链路本地自检与回读通过。所有新产物放 `dist/ota/mobile/`，**不动**既有 `/ota/android`、`/ota/harmony` 目录。

| 序 | 改动 | 文件边界（新建/修改） | 验收判据 |
|---|---|---|---|
| 1 | 抽出共享 Ed25519 函数库（单点实现，避免三份复制） | 新建 `scripts/lib/ota-ed25519.ps1`；改 `scripts/android-ota-publish.ps1`、`scripts/harmony-ota-publish.ps1`、`scripts/ota-embedded-pubkey-selftest.ps1` 改为 dot-source（保留原 CLI 行为与输出） | 原 `-SelfTest`、RFC 向量、跨实现定标全部通过；签名输出逐字节不变 |
| 2 | 新建 unified mobile 清单生成/签名脚本 | 新建 `scripts/mobile-ota-publish.ps1`（参数：`-Platform android\|harmony`、`-Package`、`-Version/-VersionCode`、`-Abi`、`-MinSdk/-Api`、`-Channel stable\|beta`、`-MinVersion`、`-RolloutPercent`、`-NotesFile`、`-BaseUrl`、`-OutDir`、`-KeyFile`、`-SignOnly`/`-CheckOnly`） | 生成 UTF-8 无 BOM `manifest.json`（字段顺序固定）+ `manifest.json.sig`（原始字节 Ed25519，base64 单行，64B 解码）；本地用内嵌公钥验签通过；篡改任一字节失败；不改原扁平清单协议 |
| 3 | 发布前制品质检门禁 | 新建/扩展 `scripts/mobile-ota-precheck.ps1`（或并入 2）：Android 调 `apksigner verify --print-certs`/`aapt2 dump badging` 校验包名、versionCode、证书指纹；Harmony 调 `scripts/verify-hap-signature.ps1`，**必须 `PASS profile_type=release`** | 任一失败即非零退出且不产出 `manifest.json` |
| 4 | 发布回读门禁 | 新建 `scripts/mobile-ota-verify-live.ps1`：对 `/ota/mobile/manifest.json`、`.sig`、包 URL 做回读（字节级 sha256、签名、size、Content-Type、`Cache-Control: no-cache, must-revalidate`、服务器 `stat Change`） | 输出 `MOBILE-OTA-LIVE=PASS` 或 `FAIL reason=...`；不以只读 HEAD/Last-Modified 作为完成判据 |
| 5 | 旧入口兼容与官网入口 | 保留 `android-ota-publish.ps1`/`harmony-ota-publish.ps1` 不改行为；`site-server/site/download.html` 仅新增 `/ota/mobile/manifest.json` 链接（旧 Android 链接保留）；`en/download.html` 同步英文文案 | 旧客户端仍可读 `/ota/android/manifest.json`；新链接可用 |
| 6 | 发布文档/清单更新 | `DELIVERY.md` §十七增加 mobile 门禁条目（`.sig` 验签、包全量下载 SHA、缓存头、无 beta 泄漏）；`RELEASE.md` 增加 mobile 发布顺序与回滚口径；`docs/release-signing-requirements.md` 补“.sig/原始字节签名”说明（**只写引用方式，不写私钥路径**） | 文档条款可复算；AGENTS“一次签名”原则延续 |
| 7 | 客户端（M1/M2，后续） | Harmony：`crates/easyssh-ohos/src/ota.rs` 新增 `easymobile-ota-v1` 解析与原始字节验签（先验 `.sig` 再解析）；`Me.ets` 默认地址切 `/ota/mobile/manifest.json`；移除 `hdc install` 展示改为“打开官网下载页”；加每日自动检查与 beta 开关；锁定官方地址（beta 隐藏开关）。Android：`crates/easyssh-android/src/ota.rs`、`ota_canon.rs`、`android/.../MeScreen.kt` 同步；`DataStoreSettings.kt` 默认地址改正式域名 | 失败不显示“已是最新”；`OTA_VERSION` 防降级；`profile_type=release` 前置；旧清单双读兼容 |
| 8 | 灰度/渠道 | 客户端用 `installId` 哈希分桶：`bucket = int(sha256(installId + ":" + channel + ":" + versionCode)[0..7]) % 100`，`bucket < rolloutPercent` 才提示；beta 仅设置内开关可见 | 同设备同版本桶稳定；stable 默认 100/beta 独立 |
| 9 | 回滚/撤回 | manifest 备份命名 `manifest.json.bak-<ts>`；回滚=原子恢复上一份 manifest+.sig（新客户端会因 versionCode 不高于当前而拒绝降级，等效“停止推送”）；功能缺陷=发更高 versionCode 热修；不支持应用内自动降级 | 回滚后新请求读回旧清单哈希；已升级用户不被降级；发布日志记录作废哈希 |

**明确不在本次报告内实施**：不改任何源码/脚本/官网/服务器；不生成密钥、不运行脚本、不构建 HAP/APK、不执行 `disable-harmony-ota.ps1`、不写任何线上路径。

---

## 五、建议的 `easymobile-ota-v1` manifest JSON 示例

> 约定（设计，非现行实现）：
> - `manifest.json`：UTF-8 无 BOM、字段顺序稳定、无尾随注释；**签名覆盖原始字节**（不含 BOM；换行/空白都计入签名），客户端必须先验 `.sig` 再 `JSON.parse`。
> - `manifest.json.sig`：对 `manifest.json` 原始字节的 Ed25519 签名 64 字节的 **标准 base64 单行**（88 字符，允许末尾 1 个 LF，解码后必须 64 字节）；用现有内嵌公钥验签（指纹 `949e8a210e041e46`）。旧公钥/旧协议继续服务旧清单。
> - `url` 必须 HTTPS 且与清单同域（`https://easyssh.cn/ota/mobile/...`），包文件路径带版本与 ABI，不可变；禁止 `http://`。
> - 每个平台一个 `appId`；`variant` 以 `platform + appId + channel + abi + minSdk/api + versionCode` 唯一。
> - `minVersion` 为可升级的最低本机版本（低于此版本提示走官网完整安装，不做跨大版本升级）。
> - `rolloutPercent` 0–100 整数；0=暂不推送（用于未就绪渠道/停用），100=全量；`beta` 仅设置内开关可见。
> - `notes`/`publishedAt` 发布后不可改；文案先定稿（延续“一次签名”原则）。

```json
{
  "schema": "easymobile-ota-v1",
  "generatedAt": "2026-12-20T02:00:00Z",
  "platforms": {
    "android": {
      "appId": "cn.easyssh.app",
      "variants": [
        {
          "channel": "stable",
          "abi": "arm64-v8a",
          "minSdk": 26,
          "version": "5.4.0",
          "versionCode": 5040000,
          "url": "https://easyssh.cn/ota/mobile/android/EasySSH-android-5.4.0-arm64-v8a.apk",
          "sha256": "<64位小写hex，发布时由脚本填入>",
          "size": 16424347,
          "minVersion": "5.3.10",
          "rolloutPercent": 100,
          "notes": "修复：……（一次定稿，含平台限定语）",
          "publishedAt": "2026-12-20T02:00:00Z"
        },
        {
          "channel": "stable",
          "abi": "armeabi-v7a",
          "minSdk": 26,
          "version": "5.4.0",
          "versionCode": 5040000,
          "url": "https://easyssh.cn/ota/mobile/android/EasySSH-android-5.4.0-armeabi-v7a.apk",
          "sha256": "<64位小写hex，发布时由脚本填入>",
          "size": 0,
          "minVersion": "5.3.10",
          "rolloutPercent": 100,
          "notes": "同版本功能说明（与 arm64 保持逐字一致）",
          "publishedAt": "2026-12-20T02:00:00Z"
        },
        {
          "channel": "beta",
          "abi": "arm64-v8a",
          "minSdk": 26,
          "version": "5.4.1-beta.1",
          "versionCode": 5040101,
          "url": "https://easyssh.cn/ota/mobile/android/EasySSH-android-5.4.1-beta.1-arm64-v8a.apk",
          "sha256": "<64位小写hex，发布时由脚本填入>",
          "size": 0,
          "minVersion": "5.3.10",
          "rolloutPercent": 100,
          "notes": "内测版：仅设置内开启 beta 渠道可见",
          "publishedAt": "2026-12-20T02:00:00Z"
        }
      ]
    },
    "harmony": {
      "appId": "cn.easyssh.app",
      "variants": [
        {
          "channel": "stable",
          "abi": "arm64-v8a",
          "api": 19,
          "version": "5.4.0",
          "versionCode": 5040000,
          "url": "https://easyssh.cn/ota/mobile/harmony/EasySSH-harmony-5.4.0-arm64-v8a.hap",
          "sha256": "<64位小写hex，仅 release profile 签名包可发布>",
          "size": 0,
          "minVersion": "5.3.10",
          "rolloutPercent": 100,
          "notes": "鸿蒙版：仅当 verify-hap-signature.ps1 输出 PASS profile_type=release 时才允许写入本清单；已装 debug 签名版需先卸载再装正式版",
          "publishedAt": "2026-12-20T02:00:00Z"
        }
      ]
    }
  }
}
```

> 说明：Harmony 条目在上架延后/未取得 release 证书前**不得**实际进入可服务清单（`rolloutPercent` 置 0 或直接不写该 variant）；当前 `harmony/build-profile.json5` 只有 `debugKey`，所以上例仅定义结构。当前 HB 版本 `5.3.10/5031000`，下一个待发版本号仅为示例占位 `5.4.0/5040000`，落地时必须由发布脚本从 `harmony/AppScope/app.json5`、`android/app/build.gradle.kts` 读取并交叉核对。

### 5.1 分离签名（`.sig`）落地清单

1. 发布机生成 `manifest.json` 字节（UTF-8 无 BOM，固定字段顺序，`ConvertTo-Json` 输出后冻结；不再改动任何字节）。
2. 计算 `sig = Ed25519.Sign(seed, manifestBytes)`，写 `manifest.json.sig`：`base64(sig)` + 换行（ASCII）；签名前打印 `sig` 的 SHA-256 与公钥指纹（不打印私钥）。
3. 本地闸门：`Verify(embeddedPubkey, manifestBytes, sig) == true`；篡改 manifest 任意 1 字节或 `.sig` 任意 1 字节必须验签失败；`sig` 解码长度必须 64。
4. 客户端（后续）：读取 `manifest.json` 与 `manifest.json.sig` 两个响应体；**在解析 JSON 前**先对 manifest 原始字节验签，失败即 `OTA_VERIFY` 并中止；旧 `/ota/android|harmony/manifest.json` 仍按旧内嵌签名协议处理，双读期不混用协议。
5. 禁止把 `.sig` 放进 `/ota/mobile/manifest.json` 的 JSON 字段内（否则改变被签名字节）；禁止把签名结果重新序列化后的文本当作验签对象。
6. 签名与公钥：沿用现有 Ed25519 发布钥（公钥指纹 `949e8a210e041e46`）；如需轮换，必须按现有“新旧公钥双内嵌+旧钥作废记录”流程（`DELIVERY.md:28-32`），不在发布的同一提交里混入密钥变更。

### 5.2 发布顺序（含缓存/回读门禁）

1. **定稿**：`notes` 写进 `docs/...` 定稿块并逐字校验（`-ceq`）；确定 `version/versionCode/abi/minSdk/channel/minVersion/rolloutPercent`；版本号与 `build.gradle.kts` / `app.json5` 交叉一致。
2. **制品自检**：Android `apksigner verify --print-certs` + `aapt2 dump badging`（包名/versionCode）；Harmony `verify-hap-signature.ps1` 必须 `PASS profile_type=release`。
3. **上传安装包**：先传到版本化不可变路径（`/ota/mobile/android/...`、`/ota/mobile/harmony/...`），**上传临时名再服务端原子 rename**；全量下载回读 `size` 与 `sha256`（不能只看 HEAD）。
4. **生成并签名清单**：`manifest.json` + `manifest.json.sig`；本地验签与字节哈希留痕。
5. **上传 `.sig`**：先上传 `manifest.json.sig`（临时名→原子 rename），回读字节与 sha256。
6. **最后替换清单**：上传 `manifest.json`（临时名→原子 rename）作为唯一原子切换点；旧清单保留备份 `manifest.json.bak-<ts>`（含对应 `.sig`）。
7. **服务端缓存/类型**：`/ota/mobile/manifest.json` 与 `.sig` 响应 `Cache-Control: no-cache, must-revalidate`（或更强）、`application/json` / `application/octet-stream`；上线后用 `curl -I` 回读确认头生效。
8. **全量回读门禁**：回读清单字节与本地逐字节相等、`.sig` 验签通过、包 URL 全量下载后 size+sha256 一致、服务端 `stat` 取 `Change`（不只 `Last-Modified`）、旧入口 `/ota/android/manifest.json` 仍 200；全部通过才输出发布完成。
9. **回滚**：原子恢复上一份 `manifest.json`+`.sig`（并备份当前）；因新客户端严格 `versionCode` 递增，已升级用户不会被降级；严重缺陷发布更高 `versionCode` 热修；可配置 `rolloutPercent` 降为 0 或删除对应 variant 实现停推（保留清单签名完整）。所有作废清单哈希写入发布日志，保证一版只有一个最终哈希。

---

## 六、明确排除项 / 不做的内容

- 不修改任何源码、脚本、官网页面、构建配置、发布文档（本报告为唯一写入文件）。
- 不构建 APK/HAP、不运行 PowerShell 发布/停用/自检脚本、不改 `dist/`、不执行 `git` 写操作。
- 不连接真机/模拟器（不 `adb`/`hdc`）、不安装/卸载/启动任何应用。
- 不联网：不对 `easyssh.cn`、Gitee、GitHub 或任何 URL 发请求；不输出“本次线上回读”的结论。
- 不读取、打印、复制任何私钥、keystore 口令、SSH 密钥、凭据内容或本机敏感绝对路径；涉及密钥/签名路径处只写引用方式（`EASYSSH_OTA_KEY_FILE`、`-KeyFile`、`verify-hap-signature.ps1 -Hap`）。
- 不实现 `updateManager`/AppGallery 上架（设计文档与 LB 2026-12-19 拍板：上架延后，首版走自有清单 + 官网/系统侧载）。
- 不评估/修改 Windows 桌面 OTA 链、不涉及 `/ota/android`、`/ota/harmony` 旧协议的字段变更（旧入口保留兼容）。

---

## 七、复核索引（主要文件）

- `scripts/android-ota-publish.ps1`、`scripts/harmony-ota-publish.ps1`、`scripts/ota-embedded-pubkey-selftest.ps1`、`scripts/disable-harmony-ota.ps1`、`scripts/verify-hap-signature.ps1`
- `crates/easyssh-ohos/src/ota.rs`、`crates/easyssh-android/src/ota_canon.rs`、`crates/easyssh-android/src/ota.rs`
- `harmony/entry/src/main/ets/pages/Me.ets`、`harmony/build-profile.json5`、`harmony/AppScope/app.json5`、`harmony/entry/src/main/module.json5`
- `site-server/site/download.html`、`site-server/site/en/download.html`
- `DELIVERY.md:1-80,220-243`、`RELEASE.md:195-224`、`docs/it-v535b/harmony-ota-disabled-20261213.md`、`docs/it-v535b/manifest-live-final.json`、`dist/ota/harmony/manifest.json`
- 工作区级：`docs/六项目手机端OTA方案-20261219.md:24-34,74-79`、`docs/ota-plan-easyssh-easyrdp-20261219.md:19-27,35-72`
