# 鸿蒙 OTA 暂停对外（2026-12-13 20:21）

- **原因**：HAP 为 **debug profile**（叶子证书 Subject 含 `,Development`；profile 含 `device-ids` 白名单）⇒ **普通设备不可安装**。
  hap-sign-tool verify-app 实测：`profile type is: debug`、`verify: Verify success`（密码学有效，但用途是调试）。
- **影响面**：线上 `/ota/harmony/manifest.json` 已移入 `ota/harmony/disabled/`（对外 404）；`download.html` 的 HarmonyOS 行改为“暂不提供下载（签名升级中）”；Windows 与 Gitee 入口不受影响。
- **恢复条件**：取得正式 release 证书 + 发布型 `.p7b` profile → 重签 HAP → `scripts/verify-hap-signature.ps1` 输出 `HAP-SIGN-RESULT=PASS profile_type=release` → 恢复 manifest 指向并还原页面文案。
- **回滚**：`scripts/disable-harmony-ota.ps1 -Rollback manifest.json.bak-disable-<ts>`（manifest）+ 服务器 `download.html.bak-harmony-disabled-<ts>`（页面）。
- **裁定依据**：LB 2026-12-13 20:29 裁定「此事暂不解决，选 2」；LEAD 2026-12-13 关于鸿蒙路线 1/2 的决策；LB 2026-12-13 20:14 关于渠道数量的裁定见 `RELEASE.md`「发布渠道口径」。

## 恢复时的一个坑（写清，防将来踩）

已装 **debug 签名**的用户，**不能**被 **release 签名**的包“覆盖升级”——鸿蒙按签名校验，签名不同视为不同应用。

⇒ 恢复 OTA 时，需在发布说明里写明：**鸿蒙用户需先卸载调试版，再装正式版**（或提供“迁移指引”）。

⇒ 这一点不影响本次降级，但它决定“将来恢复时用户怎么过渡”。