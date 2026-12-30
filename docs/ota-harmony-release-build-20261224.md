# EasySSH HarmonyOS 5.4.1 release HAP 构建记录（2026-12-24，LEAD 执行）

- 目标：使用 AGC release 证书/Profile 构建并验签正式 release HAP，替换旧的 debug-profile release 模式 HAP。
- 版本：5.4.1 / versionCode 5040100；bundleName `cn.easyssh.app`。
- 说明：本文只记路径与公开指纹，**不含口令/私钥**。

## 1. 证书材料（仓库外）

- p12：`D:\harmony-key\EasySSH-release.p12`
- cer：`D:\harmony-key\EasySSH-release.cer`（leaf 证书 SHA-256 `F6:33:18:43:31:EF:4C:01:65:1C:D9:51:45:0A:4E:29:05:71:FB:64:1C:0E:2C:E6:E3:AF:05:00:D0:23:4F:2B`）
- p7b：`D:\harmony-key\EasySSH-release.p7b`
- `hap-sign-tool verify-profile`：`verifiedPassed=true`，`type=release`，`bundle-name=cn.easyssh.app`，`app-identifier=6917623485320342616`，`app-distribution-type=app_gallery`。
- 关键核对：p7b 内 distribution-certificate 指纹必须等于 `.cer` 的 leaf 指纹（本轮最终路径已核对一致；初始下载的一个 p7b 绑定的是旧 `F8:99…` 证书，已作废替换）。
- 签名配置：DevEco 写入 `EasySSH\harmony\.sign\sign-config.json5` 的 `release` 配置（`.sign/` 已在 `.gitignore`）；`build-profile.json5` 保留原始 default。

## 2. 构建命令

构建时临时把 `build-profile.json5` 的 `products[0].signingConfig` 由 `default` 改为 `release`，构建后已恢复原备份 `build-profile.json5.bak-lead-release-20261224`。

```powershell
# 工作目录 EasySSH\harmony
hvigorw.bat assembleHap -p buildMode=release --no-daemon
# exit=0；33 tasks, 25 executed, 8 up-to-date；BUILD SUCCESSFUL in 1 min 9 s
```

## 3. 产物与验签

- 源产物：`EasySSH\harmony\entry\build\default\outputs\default\entry-default-signed.hap`
- 大小：17,307,212 B
- mtime：2026-12-24 13:06:13
- SHA-256：`3cad47aa71b4bf43fc43e44ec4f05a478c83bda65cd0ad0afe8975a83ac70968`
- 验签命令：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File EasySSH\scripts\verify-hap-signature.ps1 `
  -Hap EasySSH\harmony\entry\build\default\outputs\default\entry-default-signed.hap
```

- 验签结果：`HAP-SIGN-RESULT=PASS profile_type=release`，`verify_exit=0 verify_success=True`。

## 4. 下一步（未执行）

- 归档 release HAP 到 `dist/release/` 并更新发布清单/BUILD-MANIFEST；
- CH-B 真机安装/升级验证（此前 debug profile 的 HAP 不能直接用 release 签名覆盖；按项目发布窗处理）；
- 更新 mobile OTA manifest 的 harmony variant 与官网 Harmony 下载行；
- 走正式发布闸门与回读。
