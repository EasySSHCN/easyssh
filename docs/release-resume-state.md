# EasySSH v5.3.2 发布完成报告（2026-12-10 15:56 收官）

> 本文件原为 dsh 重启交接，现更新为**发布完成记录**。

## 一、发布结果（全部上线验证通过）

| 渠道 | 内容 | 验证 |
|---|---|---|
| **Windows 官网** | EasySSH v5.3.2：portable.exe（18.6MB/SHA256 b808d50…）/ win32-x64-portable.zip / update.exe / gateway 套件 / source.zip | 官网 latestVersion=5.3.2、changelog 置顶 v5.3.2 条目（124 条）；**verify-release 4/4 PASS**（首页版本/changelog/两个下载票据 ok:true）；Gitee Release 附件已挂 |
| **安卓自建 OTA** | https://easyssh.cn/ota/android/manifest.json（525B Ed25519 签名）+ app-release.apk（20.3MB） | 两 URL 均 **200**；脚本 SelfTest 与 Rust ota_canon 逐字节同构 |
| **鸿蒙自建 OTA** | https://easyssh.cn/ota/harmony/manifest.json（543B Ed25519 签名）+ HAP（10.34MB） | 两 URL 均 **200**；SelfTest RFC 8032 向量通过 |
| **需求池** | R-20261210-001（手机版 UI 重构）/ R-20261210-002（扫码导出）→ **完成发布 @ 5.3.2** | 已流转（statusHistory 含发布证据） |

## 二、真机回归摘要（真机测试已全部释放并善后）

- **CH-A 安卓**（11:42 前）：12 项 PASS——终端四层根因修复真连接（125ms→回显）、11 条快捷种子 chips 注入执行、启动锁全链路（PIN 设置→冷启锁屏→PIN 解锁）、WebDAV 推送/拉取往返（ESSHBAK1 信封、六敏感字段零明文、保守合并）、known_hosts 首连采集、密钥生成 UI、浅色错档主色、品牌闪电图标、主机去重+状态回写
- **CH-B 鸿蒙**（14:06–14:29）：品牌闪电图标桌面、四 Tab 空态、我的全分组、**四语真繁体即时切换**（啟動鎖/生物辨識/閘道/巨集/會話/意見回饋）、外观双主题五皮肤、**浅色主题即时生效**；3 个 UI bug（语言页简体文字缺失/标题错显/棕底提示条）已修并重编 HAP
- **善后**：CH-B force-stop + bm clean 清数据 + 回桌面，干净 APP 保留；CH-A/CH-B 台账释放行均已登记

## 三、OTA 密钥（生产资产）

- 私钥：`keys/ota-ed25519.key`（**绝不提交/外发**）
- 公钥：`dCXX0unDhXX380iOBX3F3QJwbNX/MO2ZrbXWgmRrAOY=`（已注入 crates/easyssh-ohos/src/ota.rs + easyssh-android/src/ota.rs） —— **旧公钥，2026-12-12 已作废**；新公钥 `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=`，指纹 `949e8a210e041e46`
- 指纹：3d71771fd557cf43 —— **旧公钥，2026-12-12 已作废**；新公钥 `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=`，指纹 `949e8a210e041e46`

## 四、后续建议

1. 鸿蒙应用市场正式上架：按 docs/harmony-market-prep.md 清单办理（AGC 发布证书/Profile、隐私政策、商店物料）
2. 已知待补项（不阻塞发布）：SFTP 远程列表疑测试 server 兼容（真机复验需合法 SSH 目标）、断线重连自动路径真机复验、四语安卓端 API33+ 设备验证
3. 安卓 release APK 当前为 debug 签名占位——商店/正式分发前需换生产密钥重签

## 一、已完成（落盘确认）

| 项 | 状态 |
|---|---|
| v5.3.2 三端产物 | dist/EasySSH-5.3.2-portable.exe（18.6MB, SHA256 b808d50…）等全套 + HAP + APK |
| smoke-gate | ✅ 通过（FileVersion 5.3.2 + 启动冒烟） |
| prepare-release | ✅（README 小节/features 双语/site-data 英文日志） |
| 需求池 | R-20261210-001/002 已入池并流转"已开发未发布" |
| 三端版本号 | 5.3.2 统一（tauri.conf/Cargo.toml/鸿蒙 5030200/安卓 5030200） |
| CH-A 回归 | 12 项 PASS（终端四层根因修复/chips/启动锁/WebDAV 往返加密审计/known_hosts/密钥/浅色/图标/去重） |
| CH-B 回归 | 完成（品牌图标/四 Tab/我的全分组/四语真繁体即时切换/外观双主题五皮肤/浅色即时生效）；3 UI bug 已修（F-06 EText 塌陷防御/F-08 note2 中性化/F-07 默认标题保险），HAP 重编 10.34MB |
| CH-B 善后 | ✅ force-stop + bm clean 数据清除 + 回桌面，干净 APP 保留 |
| OTA 密钥 | **已生成**：私钥 keys/ota-ed25519.key；公钥 base64 `dCXX0unDhXX380iOBX3F3QJwbNX/MO2ZrbXWgmRrAOY=`（hex 7425d7d2…b00e6，指纹 3d71771fd557cf43） | —— **旧公钥，2026-12-12 已作废**；新公钥 `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=`，指纹 `949e8a210e041e46`
| Ed25519 自检 | ✅ RFC 8032 §7.1 向量逐字节一致 + 自签自验 + 篡改拒绝（scripts/harmony-ota-publish.ps1 -SelfTest） |
| OTA 公钥注入 | ✅ 双端 ota.rs 已填公钥（easyssh-ohos/easyssh-android） |
| 鸿蒙 so 重出 | ✅ build-ohos-bridge -Arch both -Install 完成（含 OTA 导出 + 公钥），已拷 harmony/entry/libs |

## 二、重启后待办（按序）

1. **重编 HAP**（含新 so）：`cd harmony && hvigorw --mode module -p product=default default@EntryAbility assembleHap` → 确认 10.3MB+ 产物
2. **安卓 OTA 收尾**（ad-ota2 被重启杀，需重跑）：任务书=Kotlin 门面（SshBridge otaCheck/otaDownload）+ AboutScreen 检查更新接线 + FileProvider + `scripts/android-ota-publish.ps1`（以 harmony-ota-publish.ps1 为模板逐字节同构）+ build-rust.ps1 + gradlew assembleDebug。**公钥已填好，勿再改 ota.rs 常量**。
3. **安卓重编**：build-rust.ps1（含 ota 导出）→ gradlew assembleDebug assembleRelease
4. **OTA 物料打包**：
   - 鸿蒙：`scripts\harmony-ota-publish.ps1 -Hap <path> -Version 5.3.2 -VersionCode 5030200 -Url https://<域名>/ota/harmony/EasySSH-5.3.2.hap -KeyFile keys\ota-ed25519.key -OutDir dist\ota\harmony`
   - 安卓：`scripts\android-ota-publish.ps1`（待 ad-ota2 交付）→ dist\ota\android
5. **发布**：OTA 目录上传（服务器 /ota/ 路径，走 push-release 的 SSH 通道或 scp）+ 桌面版 push-release（dist 全套）
6. **收尾**：回归文档补 CH-B 结果（已大部分归档）；台账已加释放行（CH-A/CH-B 均释放）

## 三、环境资产（重启后需重建）

- dev SSH server：tools/dev-ssh-server.py :2222（重启后需重新拉起）
- WebDAV：wsgidav :8899 匿名（root=tools/davroot，重启后需重新拉起）
- CH-B hdc：`hdc tconn 192.168.200.218:38735`（设备已清数据回桌面，干净 APP 保留）
- CH-A adb：192.168.200.161:5555（设备空闲）

## 四、红线提醒

- 手机 APP 禁连本机桌面 192.168.200.25（RDP 类只许 .26:3389）
- 真机测试结束必须三步善后（force-stop→回桌面→清数据→保留 APP）
- 生产密钥 keys/ota-ed25519.key 绝不提交/外发


---

## 十、会话归档快照（2026-12-10 19:25，实测核验）

**归档时线上矩阵（curl 实测）**
| 端 | 版本 | 通道 | 状态 |
|---|---|---|---|
| Windows | 5.3.2 | 官网 easyssh.cn + Gitee Release | verify-release 4/4 PASS（latestVersion=5.3.2） |
| 安卓 | 5.3.3 | https://easyssh.cn/ota/android/ | manifest v5.3.3/5030300 200；APK 20,301,703B |
| 鸿蒙 | **5.3.4** | https://easyssh.cn/ota/harmony/ | manifest v5.3.4/5030400 200（sha 9638bf09…）；HAP 10,308,331B 200 |

**产物存证**：dist/EasySSH-5.3.2-portable.exe 18,607,616B @11:54 · HAP 10,308,331B @19:04 · app-release.apk 20,301,703B @17:29 · 双端 manifest 在 dist/ota/

**需求池**：完成发布 68 / 已关闭 2 / 未完成 **0**

**真机**：CH-A、CH-B 均空闲且已完成三步收尾（force-stop + 清数据 + 回桌面 + APP 保留干净）；台账释放行 [14:29]/[18:48]/[19:06] 齐全

**无遗留**：后台 job 全 completed/killed；子代理全 inactive

**归档后新会话接手要点**
1. 代码状态：鸿蒙 39 处动态文本已改原生 Text（tools/convert-dynamic-etext.py；备份 docs/backup-etext/）；安卓 connectJob 重连修复已入
2. 发版流程：harmony-ota-publish.ps1 / android-ota-publish.ps1（键 keys/ota-ed25519.key，公钥已内嵌双端 ota.rs）
3. 待补项（非阻塞）：安卓 release APK 重连修复仅 debug 真机验；真实 sshd 重连终验；鸿蒙应用市场手续
4. 真机测试规则：读《真机通道监管.md》+ EasySSH/AGENTS.md（申请→提醒→coord 批复→三步收尾→释放）
