# EasySSH v5.3.9 发布批准申请（RELEASE-APPROVAL）

申请时间：2026-12-12 15:25
申请方：EasySSH 主线会话
发布版本：**5.3.9**（`VERSION` = 5.3.9；安卓 `versionCode` 5030900；鸿蒙 `versionCode` 5030900）

## 一、产物与哈希（`dist/release/`，可直接 `sha256sum -c`）

| 产物 | 字节 | mtime | SHA-256 |
|---|---|---|---|
| `EasySSH-android-5.3.9.apk` | 16,424,351 | 2026-12-12 07:30:10 | `2f7254d5186d1ff97aa0cdb6b1f74ff660ba98a2f045e6dba5d5f8017cb605c8` |
| `EasySSH-harmony-5.3.9-unsigned-cert.hap` | 10,721,842 | 2026-12-12 07:40:48 | `2881b70be2e8d19d38504c49bf610c09d9ac44a3afca9c320b9e7cdc02caf2c2` |
| `manifest-android.json` | 7,364 | 2026-12-12 13:22:53 | `dc345f2803505691d2e58f0728a054e594cc1ee8dc29922f4867e4c033d9b181` |

- `SHA256SUMS.txt`：**无 BOM**（首字节 `32 66 37`）、3 行、纯文件名；LEAD 与本人各复算一次 **全 MATCH**
- 安卓签名证书 SHA-256：`6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`（`CN=EasySSH, OU=Mobile`，alias `easyssh-release`）
- OTA 公钥（Ed25519）：`8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=`，指纹 `949e8a210e041e46`（旧钥已作废）

## 二、线上预期值（部署后回读应等于）

| 项 | 预期 |
|---|---|
| `https://easyssh.cn/ota/android/manifest.json` | `version=5.3.9`、`versionCode=5030900`、`apkUrl=https://easyssh.cn/ota/android/EasySSH-android-5.3.9.apk`、`sha256=2f7254d5…7cb605c8`、`signature` 64B |
| 该 apkUrl 直链 | 200、`content-length=16424351`、下载后 sha256 同上 |
| 鸿蒙 OTA | **不发布**（`dist/ota/harmony/manifest.json` 保持 5.3.4；本版 HAP 为 debug 证书侧载包，按裁定不进 OTA/市场） |

## 三、验证状态（按《发布批准权限》五条）

| 判据 | 状态 |
|---|---|
| 1 方案条款落实 | 池 80 条全部结项（完成发布/记录/未取证-待补验三类），未完成项均有理由 |
| 2 证据可复算 | 三产物哈希 ↔ SUMS ↔ `VERSION`/manifest 版本串三处一致 |
| 3 行为级验证 | 安卓 C-01 全量、E9/6.1.5/6.2.3/2.15/F-34/F-35 真机 PASS；鸿蒙 C-01 五条、C-02 全绿、E5 四条、F-26~F-32、F-38①②、私钥 Picker 均真机 PASS |
| 4 真机判据 | 见上；**E5 安卓侧：连接链路已打通**（`dots=7 / secretLen=7 / 服务端 AUTH-ATTEMPT len=7 ok=True / ESTABLISHED=True`），**但"传输通知三判据"未取证** |
| 5 红测试/未验证项 | **E5 三判据未取证**（原因：14:57 窗口到点；已完成连接，未及 SFTP 下载→通知→服务→双时间戳）；**E6 未取证（限 uitest 注入，非缺陷）**；**C-03 未取证（需第二端同时改动）**。三项均在 `DELIVERY.md` 第四/七节与矩阵单列，**未写"已验证"** |

## 四、发布动作（批准后执行）

1. 上传 `EasySSH-android-5.3.9.apk` + `manifest.json` 到 `https://easyssh.cn/ota/android/`（**manifest 最后上传**，避免半成品被拉取）；
2. 部署后回读：`curl -s https://easyssh.cn/ota/android/manifest.json` 校验 version/versionCode/sha256/signature；`curl -I` apkUrl 校验长度与 200；
3. 用新公钥验签一次线上 manifest（本地 selftest 同源实现）；
4. 鸿蒙侧仅归档侧载包，不动 OTA 清单；
5. 发布记录写入 `docs/RELEASE-KEY.md` 与 `release-log.md`。

## 五、若批准附带条件

- 若要求先补 E5：已申请 8min CH-A 窗（`req-mxk2hdqz-9pf0z3`），只补四步；拿到即改 PASS 再发。
- 若接受"未取证单列"发版：按本文件第三节第 5 条口径执行，交付清单保持现状（不写"传输功能已验证"）。
