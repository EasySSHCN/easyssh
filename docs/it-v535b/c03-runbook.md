# C-03 WebDAV 冲突裁决 — 双端构造 Runbook（EasySSH）

> 目的：C-03 冲突弹层需要「同一 host:port:user 两端都改过」才触发（代码：`MeScreen.kt:738-797`、`Me.ets:932-1022`）。单设备构造不出，故用 **CH-A(安卓) + CH-B(鸿蒙)** 作为两个端，PC 侧跑同一个 wsgidav 作为共享 WebDAV 服务。
> 通道纪律：两窗**串行**（单通道规则），每窗结束按三步收尾。

## 0. PC 侧前置（开窗前完成）

```powershell
cd B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH
# 清空 davroot 里旧的 esshbak，避免干扰
Remove-Item tools\davroot\*.esshbak -Force -ErrorAction SilentlyContinue
Start-Process python -ArgumentList '-m','wsgidav.server.server_cli','--port=8899','--host=127.0.0.1','--root=tools\davroot','--auth=anonymous','--server=cheroot' -WindowStyle Hidden
Start-Sleep 4
curl.exe -s -o NUL -w "PROPFIND -> %{http_code}`n" -X PROPFIND -H "Depth: 0" --noproxy '*' http://127.0.0.1:8899/
# 期望 207
```

## 1. CH-A（安卓）第 1 段：建 c03 并推送

1. `adb -s 192.168.200.161:5555 reverse tcp:8899 tcp:8899`、`reverse tcp:2222 tcp:2222`
2. 启动 App → 我的 Tab（可点容器 `[882,2208][1152,2256]`，文本节点 bounds 为 0 不可用）
3. 「备份与同步（WebDAV）」→ 四个输入框（地址/账号/密码/同步口令）：
   - 地址 `http://127.0.0.1:8899`，口令 `test1234`
   - 点「保存」→ 点「推送」
4. 主机 Tab → ＋ 新建主机，名称 `c03`、主机 `127.0.0.1`、端口 `2222`、用户 `test` → 「保存」（**不要连接**）
5. 回我的 → 备份与同步 → 「推送」
6. **判据**：wsgidav 日志出现 `PUT /easyssh-mobile.esshbak ... 201`；`tools/davroot/*.esshbak` 出现且 mtime 为本次

## 2. CH-B（鸿蒙）第 2 段：拉取并改动后推送

1. `hdc tconn 192.168.200.218:39957`；`hdc rport tcp:8899 tcp:8899`
2. 我的 Tab → 备份与同步（WebDAV）→ 地址 `http://127.0.0.1:8899` + 口令 `test1234` → 保存 → **拉取**
3. **判据**：`hilog` 出现 `webdavPull: ... (N bytes payload)`；主机列表出现 `c03`
4. 编辑 `c03` 改名 `c03-harmony` → 保存
5. 再「推送」
6. **判据**：wsgidav 日志 `PUT ... 201`（第二次 PUT）

## 3. CH-A（安卓）第 3 段：本地也改，再拉取 → 期待冲突弹层

1. 编辑 `c03` 改名 `c03-android`（**同一 host:port:user，两端都改过**）→ 保存
2. 我的 → 备份与同步 → **拉取**
3. **判据（C-03 PASS）**：出现「同步冲突（N 项）」弹层，含 `用远端覆盖` / 保留本地 两个选项；`dump` 原文落盘（文件名 `c03-conflict.xml`）
4. 点「用远端覆盖」→ 冲突列表清空 → 出现「✔ 冲突已全部处理」

## 4. 判读

| 观察 | 结论 |
|---|---|
| 出现冲突弹层且逐项可裁决 | **C-03 PASS** |
| 无弹层、远端直接覆盖 | 需查两端 mtime 是否确实都更新（设备时钟/updatedAt 未变会导致判「相等跳过」），并把两端 mtime 打出来 |
| 无弹层且本地被保留 | 同样先查 mtime，再判定是否逻辑问题 |

## 5. 收尾（每窗都要做）

- 安卓：`am force-stop cn.easyssh.app` → `KEYCODE_HOME` → `pm clear cn.easyssh.app` → `adb reverse --remove tcp:8899`、`--remove tcp:2222`（**禁 --remove-all**）
- 鸿蒙：`aa force-stop cn.easyssh.app` → `keyEvent Home` → `bm clean -n cn.easyssh.app -c/-d` → `hdc fport rm tcp:8899 tcp:8899`
- PC：停 wsgidav（按命令行含 `wsgidav` 且 `ProcessId -ne $PID` 过滤）
