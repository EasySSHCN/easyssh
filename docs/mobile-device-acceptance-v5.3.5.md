# EasySSH 手机版 真机验收单（v5.3.5 候选 · C-01/C-02/C-03 修复批）

> 版本基线：本轮改动（41 文件 +3894/−257）已编译通过，native `.so` 已重编入包。
> 产物：
> - 安卓：`android/app/build/outputs/apk/debug/app-debug.apk`（447,953,338B @2026-12-11 11:56）
> - 鸿蒙：`harmony/entry/build/default/outputs/default/entry-default-signed.hap`（10,547,185B @2026-12-11 11:56）
> - 包名：安卓 `cn.easyssh.app`；鸿蒙 bundle `cn.easyssh.app`
>
> 测试目标：**验证 C-01 断点续传、C-02 主密码体系、C-03 冲突合并**，并回归上一轮已通过项。
> 通道：CH-A（安卓 Mate40 Pro）/ CH-B（鸿蒙 Mate60 Pro），**同一时刻只占一条**（监管规则 8）。

---

## 0. 环境准备（PC 侧，测试前 5 分钟）

```powershell
cd B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH

# ① SFTP 测试服（asyncssh，账号 test/test123，根=tools/ftproot，含 100MB big100.bin）
python tools\dev-ssh-server-asyncssh.py 2222

# ② WebDAV 测试服（wsgidav，匿名，根=tools/davroot）
python -m wsgidav.server.server_cli --host=0.0.0.0 --port=8899 --root=tools\davroot --auth=anonymous
```

**反向端口（关键：避免手机直连本机桌面 .25 红线）**

```powershell
# CH-A 安卓
adb -s 192.168.200.161:5555 reverse tcp:2222 tcp:2222
adb -s 192.168.200.161:5555 reverse tcp:8899 tcp:8899
# CH-B 鸿蒙（hdc 反向端口）
hdc -t 192.168.200.218:38735 rport tcp:2222 tcp:2222
hdc -t 192.168.200.218:38735 rport tcp:8899 tcp:8899
```

> 手机端新建连接一律填 `127.0.0.1`，**不填 192.168.200.25**。
> 若设备不支持反向端口，必须先在申请区写明改连 .25:2222/8899（非 RDP）并获 lead 明确同意。

---

## 1. 装机与冷启（5 min）

| # | 步骤 | 期望 | 证据 |
|---|---|---|---|
| 1.1 | CH-A：`adb install -r app-debug.apk` | Success，`dumpsys package cn.easyssh.app \| grep versionName` | 终端输出 |
| 1.2 | CH-B：`hdc install -r entry-default-signed.hap` | install bundle successfully | 终端输出 |
| 1.3 | 双端冷启 → 首页 | 4 Tab（主机/传输/工具/我的）+ 空态，无崩溃 | `step-1.png` |

---

## 2. C-01 断点续传（核心，20 min）

> 新建主机：`127.0.0.1:2222`，用户 `test`，口令 `test123`，名称 `lab-sftp`。

| # | 步骤 | 期望 | 证据 |
|---|---|---|---|
| 2.1 | 连上 → 传输 Tab → 远程 `/` 列表 | 列出 `big100.bin / big.bin / welcome.txt` | `step-2.png` |
| 2.2 | 下载 `big100.bin`（100MB） | 进度**真实递增**（百分比 + 已传/总量 + 速度），非"35% 占位" | `step-3a.png`（≈30%）、`step-3b.png`（≈70%） |
| 2.3 | 下载到 ~50% 时点 **暂停** | 状态变「已暂停」，进度停住；本地出现 `big100.bin.part`（大小 ≈ 已传字节） | `step-4.png` + `adb shell run-as cn.easyssh.app ls -l files/` |
| 2.4 | 点 **继续** | 从断点续传（起始百分比 ≈ 暂停处，不从 0 开始），最终 100% + 状态「已完成」 | `step-5a.png`（续传起点）、`step-5b.png`（完成） |
| 2.5 | 校验文件完整性 | PC 侧 `certutil -hashfile tools\ftproot\big100.bin SHA256` 与手机 `.part`→最终文件一致（或比对大小 104857600） | 哈希对比输出 |
| 2.6 | 上传：手机本地放一个 ≥50MB 文件 → 上传 → 中途暂停 → 继续 | 同上；远端文件大小 = 本地 | `step-6.png` |
| 2.7 | 边界：下载中直接 **取消** | 状态「已取消」，`.part` 被删除，无残留 | `step-7.png` |

**判定**：2.2 有真实百分比 + 2.4 从断点续传 + 2.5 哈希一致 = PASS。任一不满足记 FAIL 并附截图。

---

## 3. C-02 主密码体系（核心，15 min）

| # | 步骤 | 期望 | 证据 |
|---|---|---|---|
| 3.1 | 我的 → 安全 → 「主密码（与桌面同源）」→ 设置（≥8 位） | 成功提示；状态变「已设置 · 已解锁」；**记录点击到成功的耗时**（Argon2id 首次约 0.2~0.6s，安卓可能在主线程有可感卡顿） | `step-8.png` + 秒表数字 |
| 3.2 | 设 6 位 PIN | 不再落独立摘要：内部写 `lock.pin.wrap`（`getsecure` 视图可见 `lock.pin.wrap` 非空、旧 `lock.pin` 为空） | `step-9.png` |
| 3.3 | 杀进程 → 冷启 | 启动锁出现 | `step-10.png` |
| 3.4 | 输 PIN 解锁 | 成功进入首页（PIN 走 wrap → 解出同一 DEK） | `step-11.png` |
| 3.5 | 生物识别解锁（冷启后） | 指纹/面容成功 → 进入首页（DEK 由设备密钥库注回） | `step-12.png` |
| 3.6 | 我的 → 安全 → 立即锁定 | 提示已锁定；随后 PIN 仍可解锁、主密码可重新解锁 | `step-13.png` |
| 3.7 | 改主密码（旧 → 新） | 成功；用新密码可解锁，旧密码失败 | `step-14.png` |
| 3.8 | 老用户兼容（可选用旧版包升上来测） | 旧 PIN 仍能解锁；校验成功后日志/视图显示迁移为 wrap | 日志 |

**判定**：3.4 + 3.5 均能解锁 = 同一 DEK 通道 PASS；3.7 旧密码必须失败。

---

## 4. C-03 WebDAV 冲突合并（15 min）

> 目标：造出"同一会话两端都改过、本机更新"的冲突。

| # | 步骤 | 期望 | 证据 |
|---|---|---|---|
| 4.1 | 手机 A 建会话 `lab-sftp`（127.0.0.1:2222）→ 我的 → 备份同步 填 `http://127.0.0.1:8899/` + 同步口令（≥8）→ 推送 | 已推送 N 字节 | `step-15.png` |
| 4.2 | PC 侧用另一设备身份（或直接改仓库内 `.esshbak` 解包后重打包：`device:"PC-Test"`、该会话 `updatedAt` 设为**更早**时间） | 造出「远端旧、本地新」 | 终端输出 |
| 4.3 | 手机改该会话（改名/备注）并保存（mtime 变新）→ 再次拉取 | 弹出「同步冲突（1 项）」列表：显示本机时间 vs `PC-Test · 时间` | `step-16.png` |
| 4.4 | 选「保留本机」 | 冲突消失；会话内容仍是本机修改；回执「已合并：新增 0 · 更新 0 · 冲突 0」 | `step-17.png` |
| 4.5 | 再造一次冲突，选「用远端覆盖」 | 会话内容变成远端版本；**本机口令/密钥仍可连接**（凭据未被覆盖） | `step-18.png` |

**判定**：4.3 出现冲突弹层且能区分设备名/时间 = PASS；4.5 覆盖后凭据不丢 = PASS。

---

## 5. 回归（10 min，防回归）

| # | 项 | 期望 |
|---|---|---|
| 5.1 | 终端连接 + `whoami` 回显 + 辅助键条 Ctrl+C | 正常 |
| 5.2 | 快捷命令 chips | **只显示前 5 条**，行尾 ▸ 可进管理；管理页仍能看全部 |
| 5.3 | 四语切换（zh-CN/zh-TW/en/ko） | 立即生效；**系统语言改成不在四语内（如 ja）后冷启 → 应为简体中文（本轮 C-04 修复点）** |
| 5.4 | 主题暗/浅 | 浅色 accent `#059669`、暗色 `#10B981` |
| 5.5 | known_hosts / 密钥生成 / 网关页 | 无崩溃、数据仍在 |

---

## 6. 收尾（强制三步，缺一违规）

```powershell
# CH-A
adb -s 192.168.200.161:5555 shell am force-stop cn.easyssh.app
adb -s 192.168.200.161:5555 shell input keyevent KEYCODE_HOME
adb -s 192.168.200.161:5555 shell pm clear cn.easyssh.app          # 只清数据
adb -s 192.168.200.161:5555 reverse --remove-all

# CH-B
hdc -t 192.168.200.218:38735 shell aa force-stop cn.easyssh.app
hdc -t 192.168.200.218:38735 shell bm clean -n cn.easyssh.app
hdc -t 192.168.200.218:38735 rport rm tcp:2222 tcp:2222
hdc -t 192.168.200.218:38735 rport rm tcp:8899 tcp:8899
```

- **APP 保留不卸载**（LB 打开即首次运行状态）。
- 台账追加释放行；PC 侧停掉 2222/8899 两个测试服。

---

## 7. 结果记录

- 截图统一归档 `docs/it-v535/`（命名 `step-NN-<项>.png`）。
- 结果表追加到 `docs/mobile-regression-result.md` 第十节（v5.3.5 真机验收）。
- 失败项按 `F-xx` 编号进"未闭环"表，附截图 + 复现步骤。
