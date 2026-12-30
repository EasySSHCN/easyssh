# EasySSH Android OTA beta 真机验证（CH-A，2026-12-20）

- 设备：HUAWEI NOH-AN00（Mate 40 Pro），Android 12，USB serial `PQY0221128016894`（CH-A，LEAD 已批 `req-mxv33rf2-pfh1fx`，08:05–08:15 完成并释放）。
- 环境：生产签名 release 包；官方 mobile 清单最新部署为 stable=5.3.10、beta=5.4.1；未改 legacy manifest。
- 产物：
  - base：`dist/release/EasySSH-android-5.4.0.apk`，16,532,779B，SHA-256 `5d5ecd90243b730aed975ab2b2298bd8cf8eb4a0ebe4bc6a2d5581652a846002`
  - target：`dist/release/EasySSH-android-5.4.1.apk`，16,532,779B，SHA-256 `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697`
  - 线上 manifest：`https://easyssh.cn/ota/mobile/manifest.json`，6387B，SHA-256 `f5fcddc4f55a48fc110510a6ced75d4771cf8f8a1d5d7f10cfa9d79147f96406`；`.sig` 89B；`mobile-ota-verify-live.ps1` 36/36 PASS。
- 证据目录：`docs/it-v535b/ota-cha-20261220/`（XML 与截图；`01` 截图因采集管道失败为空已删除，`01` XML 保留）。

## 结果

| 步骤 | 结果 | 证据 |
|---|---|---|
| 安装 5.4.0 release（adb） | PASS，versionName=5.4.0/5040000 | `adb dumpsys package`（08:10） |
| 打开 About → Beta 渠道 → 检查更新 | PASS，弹“发现新版本 v5.4.1”、versionCode 5040100、15.77MB、notes、公钥指纹 `949e8a210e041e46` | 检查弹窗 XML/截图（现场） |
| 下载 5.4.1 | PASS，进度到 80%→完成；提示“安装包已下载（SHA-256 校验通过）” | 下载中/完成 UI；`02-about-after-install-block.xml` |
| 未知来源权限 | PASS，应用引导跳转“安装外部来源应用”，授权后返回 | 权限页 XML（现场） |
| 安装前预检 + FileProvider → 系统安装器 | PASS，系统安装器 `InstallStaging` 显示“安装来源：EasySSH” | `01-installer-puremode-block.xml` |
| 系统安装 5.4.1 | **BLOCKED（设备环境）**：华为“纯净模式增强防护”提示“应用备案状态未知/仅支持安装经过华为应用市场安全检测的应用”，页面只有“查找类似应用/取消安装”，无“继续安装”。未改系统配置。 | `01-installer-puremode-block.xml` |
| 稳定渠道检查（beta 关闭） | PASS，显示“已是最新版本 v5.4.0”（不把最新版当错误） | `03-stable-latest.xml` / `03-stable-latest.png` |
| 同签名升级验证（adb install -r 5.4.1） | PASS，versionName=5.4.1/5040100，冷启成功 | `04-about-5.4.1.xml` / `04-about-5.4.1.png`；`adb dumpsys package` |
| 启动自动检查节流 | PASS，5.4.1 冷启 10s 后日志 `EasySSHOta: auto check not due: policy=daily` | `logcat-ota.txt` |

## 收尾

- `am force-stop cn.easyssh.app` → `pm clear cn.easyssh.app` → `KEYCODE_HOME`；前台回到华为桌面，无 EasySSH 进程；`adb reverse --list` 为空。
- 设备保留 **5.4.1 release**（干净数据）供 LB 使用，未卸载。
- 测试期间授予的“安装未知应用”已还原关闭。
- 未改系统纯净模式/未改系统配置。

## 结论与遗留

- Android OTA 的检查、签名/摘要/大小校验、失败提示、安装前 APK 元数据预检、FileProvider 拉起系统安装器均真机 PASS。
- 系统安装环节被该测试机的“纯净模式增强防护”阻断，属设备环境限制（应用未在华为应用市场/未备案），不是 OTA 代码失败；需在关闭纯净模式或允许安装的设备上补一次系统安装确认与重启核对（待 LEAD/设备负责人决策，或改 CH-A 允许的系统设置后再验）。
- 本轮未更新 stable 5.4.1 清单/legacy 清单/官网下载页；待系统安装闭环验证后再走 stable 发布与回读。
