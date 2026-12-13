# EasySSH 鸿蒙侧剩余验收 · 一页操作单

> 目的：把「鸿蒙 C-01 / C-02 / C-03 无法验收」这件事变成**任何人 10 分钟可执行**的操作单。
> 进展：**F-20 已修复并真机确认**（改 `bindContentCover` 系统弹层，点顶栏 📁 成功弹出，截图 `it-v535b/bindcover.jpeg`）；F-21（默认路径 /etc）已改 `/`；F-19（btn2 改 Row）待验。
> 生成时间：2026-12-11 16:52（HAP `10,553,608B @16:37:34`）

---

## 0. 前置（一次性）

| 项 | 值 |
|---|---|
| 通道 | CH-B = `hdc tconn 192.168.200.218:40479`（**不得连 192.168.200.25**） |
| HAP | `harmony/entry/build/default/outputs/default/entry-default-signed.hap`（10,553,608B @16:37） |
| PC 测试服务（SSH/SFTP） | `python tools/dev-ssh-server-any.py 2222`（任意用户名，口令 `test123`，根目录 `tools/ftproot`） |
| 反向端口 | `hdc rport tcp:2222 tcp:2222`；用完 `hdc fport rm tcp:2222 tcp:2222` |
| 直启终端（关键技巧） | 见 §1，**必须带 `--ps termAuto 1`**，否则只预填表单不自连 |

---

## 1. 装包 + 直启（约 60 秒）

```powershell
$hdc='C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc tconn 192.168.200.218:40479
& $hdc rport tcp:2222 tcp:2222
& $hdc install -r harmony\entry\build\default\outputs\default\entry-default-signed.hap   # 必须看到 install bundle successfully
& $hdc shell "aa force-stop cn.easyssh.app"
& $hdc shell "aa start -a EntryAbility -b cn.easyssh.app --ps term 1 --ps termAuto 1 --ps termHost 127.0.0.1 --ps termPort 2222 --ps termUser test --ps termPass test123 --ps termAuth password"
```

判据：约 7 秒后顶栏出现 `●` + 「已连接 · pty/shell 已建立」。

---

## 2. F-20 复验：顶栏 `📁` 能否打开 SFTP（30 秒）

顶栏从左到右：`← ▾ 主机名 ● 📢 ⌕ 📁 ⋮`。

- **自动化**：`hdc shell "uitest uiInput click <📁 的 x> <y>"`（1260×2720 屏，📁 约在 `x≈1063, y≈196`，先 `uitest dumpLayout` 确认坐标）
- **人工**：直接点 `📁`

| 结果 | 判定 | 下一步 |
|---|---|---|
| 弹出「SFTP 文件 / 路径 / 列目录」面板 | **F-20 已确认修复**（17:01 真机 PASS） | 进 §3 跑 C-01 |
| 无反应 | F-20 仍存在 | 改走 `bindSheet` 系统弹层（见 §5） |

---

## 3. C-01：下载 + 暂停 → 继续（约 3 分钟）

在 SFTP 面板内：

1. 远程面板长按 `big100.bin`（100MB）→ 点「下载到本地」
2. 传输进度条出现后，点队列条进队列页
3. 点「暂停」→ 期望：状态「已暂停」+ 已传字节数停住
4. 再点「继续」→ 期望：**立刻**变「传输中」且百分比持续增长（对应安卓侧 F-16 的同类缺陷已在 v5.3.7 修好，鸿蒙侧需独立确认）
5. 等到 100% → 本地面板应显示 `big100.bin 100.0MB`

> **重要**：SFTP 面板走 `bindContentCover`（系统模态层），`uitest dumpLayout` **抓不到它的节点**；面板内一切断言必须用 `snapshot_display` 截图判定。
> **F-21 已修**：默认路径从 `/etc` 改为 `/`，打开面板直接「列目录」应能列出 `big100.bin`。

> 鸿蒙沙箱内无法直接 `sha256sum` 应用私有目录，故**完整性以「完成 + 本地列表显示 100.0MB」判定**，需逐字节校验请改用安卓通道。

---

## 4. C-02 / C-03

**C-02 主密码**：`我的 → 安全（经「密钥管理」进入）→「设置主密码」`

| 结果 | 判定 |
|---|---|
| 弹出「设置主密码」对话框（新密码 + 确认） | F-19 修复生效 |
| 无反应 | F-19 仍存在 → §5 |

**C-03 WebDAV 冲突**：`我的 → 备份与同步`，先「推送」再改一台主机名称再「拉取」→ 期望出现冲突弹层（本机 mtime vs 远端设备名），可选「保留本机 / 用远端」，且**凭据不丢**。

---

## 5. 若 F-19 / F-20 仍不通（已备好的两条改法）

| 缺陷 | 改法 | 依据 |
|---|---|---|
| F-20 | 把菜单/面板从自绘 Stack 浮层改为 **`bindSheet` / `bindContentCover` 系统弹层** | 终端页由 ArkWeb 承载，自绘浮层可能被 Web 层吞触摸（真机证据：`⋮` 能点、菜单项点不动，且两处 onClick 探针零输出） |
| F-19 | 「设置主密码」改为**子面板**（`panel='mpw'`）而非对话框 | 同页 `navRow`（Row+onClick 切换 panel）真机可点，是已验证可靠路径 |

---

## 6. 收尾三步（每次必做，缺一视为违规）

```powershell
& $hdc shell "aa force-stop cn.easyssh.app"
& $hdc shell "bm clean -n cn.easyssh.app -c"
& $hdc shell "bm clean -n cn.easyssh.app -d"
& $hdc fport rm tcp:2222 tcp:2222
& $hdc fport ls        # 期望 [Empty]
Get-CimInstance Win32_Process -Filter "Name='python.exe'" | ? { $_.CommandLine -match 'dev-ssh-server' } | % { Stop-Process -Id $_.ProcessId -Force }
```
**APP 必须保留在真机上**（不得卸载）。

---

## 7. 已知环境事实（省得重复踩）

- `hdc` 设备侧命令**不要带 `-t`**（本机会报 `Not match target founded`）
- `hdc rport` 删除用 `hdc fport rm tcp:A tcp:A`；`rport ls` 会报 `Incorrect forward command`，属正常
- 鸿蒙 `uitest uiInput inputText` **只能追加不能清空**；清位用 `uitest uiInput keyEvent 2071`（DEL）
- `bm dump` 的 `versionName` 为空属正常，版本以 HAP 清单为准
- 截图：`hdc shell "snapshot_display -f /data/local/tmp/x.jpeg"` + `hdc file recv …`

---

## 8. F-25c 之后：C-01 最后三条 + C-02/C-03 的可执行判据（2026-12-11 18:40 更新）

> 前置：装 `entry-default-signed.hap`（10,578,547B @18:20:58，任务卡按钮已 Row 化）
> 铁律：`TransferHub` 是进程内静态态，**暂停/继续必须在同一 App 进程内完成**，中途不要 force-stop。

### C-01 ③④⑤（10 分钟）

```powershell
$hdc='C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc rport tcp:2222 tcp:2222
& $hdc install -r harmony\entry\build\default\outputs\default\entry-default-signed.hap
& $hdc shell "aa start -a EntryAbility -b cn.easyssh.app --ps term 1 --ps termAuto 1 --ps termHost 127.0.0.1 --ps termPort 2222 --ps termUser test --ps termPass testPas123 --ps termAuth password"
# 顶栏 📁(1072,191) → 列目录(1119,263) → big100.bin 的下载(1138,483)
```

| 步骤 | 期望 | 判定 |
|---|---|---|
| 任务卡出现 | `↓ big100.bin  xx% · xxMB/100.0MB` | ②已 PASS，作基线 |
| 点「暂停」（Row 区约 951,2531） | 状态变「已暂停」、字节数**不再增长**（再点刷新对比两次数值） | ③ |
| 点「继续」（同位置） | 变回运行、字节继续增长 | ③→④ |
| 等到 100% | `100% · 104.9MB/100.0MB` | ④ |
| 上传：`本地上传` 选 `big.bin` → 远端出现 | 远端 `big.bin` 524,288B | ⑤ |

> 取证：每步 `snapshot_display` 截图 + `hdc shell hilog -x | Select-String 'xfer snapshot|sftp dl|sftp ul'`。

### C-02 主密码保存 + 冷启（5 分钟）

1. 我的 → 密钥管理（进「安全」面板）→「设置主密码」→ 输新密码（≥8 位）两次 → 保存
2. 期望：面板「主密码」由「未设置」变「已设置」；`hilog` 无 error
3. `aa force-stop` → `aa start` → 若已开「启动锁」则出现 PIN 输入；输入主密码派生的 PIN 可解锁进入
4. 判定：主密码保存成功 + 冷启可用该 PIN 解锁

### C-03 WebDAV 冲突弹层（5 分钟）

1. 我的 → 备份与同步 → 填网关地址（`http://127.0.0.1:8899`，需 PC 起 wsgidav，root `tools/davroot`）+ Token → 保存
2. 点「推送」→ 成功
3. 本机改一台主机名（产生更新 mtime）→ 点「拉取」
4. 期望：出现冲突弹层，显示「本机 mtime」vs「远端设备名」，可「保留本机 / 用远端」，且**凭据不丢**
5. 判定：弹层出现 + 两种选择都生效 + 保存后凭据仍在
