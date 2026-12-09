# 加密 PPK 真机回训步骤（操作序列 + 预期结果 + 判定标准）

> 归属：R-20261203-001 剩余项③。模拟器侧加密 PPK（v2/v3 aes256-cbc + 口令加密）已于 2026-12-03
> 端到端验收（harmony/t2-ppk-ok.jpeg、t2-ppk-v3.jpeg、t2-ppk-wrong.jpeg）；本文件把同一验收序列
> 固化为真机（HarmonyOS NEXT 实体设备）回训操作手册。2026-12-09 起草时本机 `hdc list targets`
> 返回 [Empty]，无真机可执行，故以文档先行交付，待真机到位按本手册逐步回训。
> 红线：全程使用 harmony/test-ppk/ 下的测试密钥（hmtest-*），禁止使用任何生产密钥。

## 0. 前置条件

| 项 | 要求 | 检查命令/方法 |
|---|---|---|
| 真机 | HarmonyOS NEXT 实体机 1 台，开发者模式 + USB 调试已开 | `hdc list targets` 出现 `<ConnectKey-…>` 设备号 |
| HAP | 已签名 debug/release HAP（.sign/sign-config.json5 自动签名链） | `hvigorw assembleHap` 全绿，产物在 `harmony/entry/build/default/outputs/default/*.hap` |
| 安装 | App 已装且可启动 | `hdc install <hap>` → 桌面出现「EasySSH」 |
| 测试私钥服务端 | 一个可公钥登录的 SSH 账号，其 `authorized_keys` 已录入测试密钥公钥（见 §1） | ssh 客户端以对应私钥登录成功一次 |
| 测试材料 | `harmony/test-ppk/hmtest-enc-v2.ppk`、`hmtest-enc-v3.ppk`（口令 `HmPpk2026Test`）、`hmtest-plain-v2.ppk`（对照） | 文件存在且注释行 Comment: enc-v2-py / enc-v3-py |
| 取证 | `hdc file recv` 可用（拉取截屏）或真机截屏 + 图库导出 | 任一方式可落盘 docs/harmony-ppk-retrain-*.png |

## 1. 准备公钥与服务器侧（一次性）

1. 由 `hmtest-enc-v2.ppk` 的 Public-Lines 还原公钥行（该 PPK 为 ssh-ed25519）：
   `Public-Lines` 段 base64 即 ssh-ed25519 公钥 blob；换算成 `ssh-ed25519 AAAA… enc-v2` 追加到
   测试 SSH 账号的 `~/.ssh/authorized_keys`。
   （v2/v3 两份加密 PPK 由同一底层密钥构造，公钥一致，录入一次即可覆盖两条用例。）
2. 预期：`ssh -i <对应 openssh 私钥> <user>@<host>` 口令短语 `HmPpk2026Test` 登录成功。
3. 判定：服务器侧能登录 = 后续 App 内公钥认证失败的根因在 App 侧解析/解密，而非服务端。

## 2. 用例 A：加密 PPK v2 直连成功（主用例）

操作序列：

1. 真机系统语言设为任一 supported 语言（zh/en/ko 均可；建议与最终交付截图语言一致）。
2. 启动 EasySSH → 终端页 → 认证方式点选 **PPK**。
3. 点「从剪贴板粘贴 PPK」：先将 `hmtest-enc-v2.ppk` 全文放入真机剪贴板
   （PC 侧可 `type hmtest-enc-v2.ppk | clip` 后经任意同步通道，或 `hdc shell` + 触发粘贴）。
4. 口令短语框输入 `HmPpk2026Test`。
5. 填主机/端口/用户 → 点「连接」。

预期结果：

- 状态条经历 `连接中…` → `已连接 · shell 就绪`（直连模式），xterm 出现 MOTD 与远端提示符。
- known_hosts 提示行出现 `known_hosts 已存：SHA256:…`（首次连接采集指纹）。

判定标准（全部满足才判过）：

- [ ] `whoami` 回显正确用户名；`exit` 后状态条变「已断开」。
- [ ] 认证阶段无「错误：…」红字；若出现解密/格式错误文案即失败。
- [ ] 截图取证：连接成功态（docs/harmony-ppk-retrain-encv2-ok.png）。

## 3. 用例 B：加密 PPK v3（Argon2id）直连成功

同用例 A，仅第 3 步粘贴 `hmtest-enc-v3.ppk`。预期/判定与 A 完全一致。
取证：docs/harmony-ppk-retrain-encv3-ok.png。

## 4. 用例 C：错误口令短语拒绝（负例）

同用例 A，但口令短语输入 `wrong-pass`。

预期结果：连接失败，错误文案指明密钥解密/口令错误（native ppk 层 MAC 校验不过），App 不崩溃。

判定标准：

- [ ] 出现明确错误文案（非静默挂起、非闪退）。
- [ ] 修正口令短语为 `HmPpk2026Test` 后重连可成功（证明失败确系口令而非密钥本身）。
- [ ] 取证：docs/harmony-ppk-retrain-wrongpass.png。

## 5. 用例 D：网关隧道模式下加密 PPK（回归）

1. 配置页保存网关参数（地址/Token/资源 ID，dev 或 staging 网关，禁生产）。
2. 终端页认证方式选 **PPK**，粘贴 `hmtest-enc-v3.ppk`，口令短语 `HmPpk2026Test`。
3. 连接。预期：`网关隧道 <rid>` → `隧道 :<port> 就绪 · russh 认证 <user>` → shell 就绪。

判定：与模拟器端到端验收行为一致；取证 docs/harmony-ppk-retrain-gw-ppk.png。

## 6. 回归对照（防行为回归）

- 粘贴 `hmtest-plain-v2.ppk`（无口令加密）+ 口令短语留空 → 应成功（证明加密分支未影响未加密路径）。
- 认证方式切回「口令」登录一次 → 应成功（证明 PPK 分支未污染口令分支）。

## 7. 回训记录格式（执行后回填到本节末尾）

```
- <日期> [真机 <型号>/<系统版本>] 用例A v2加密: 通过/失败 — 证据: docs/harmony-ppk-retrain-encv2-ok.png
- <日期> [同上] 用例B v3加密: …
- <日期> [同上] 用例C 错误口令: …
- <日期> [同上] 用例D 网关PPK: …
- <日期> [同上] 回归对照: …
```

## 8. 环境阻塞备注（2026-12-09）

起草当日开发机 `hdc list targets` 返回 `[Empty]`（exit 0）：无真机、无模拟器在线。
本手册即任务③在无真机环境下的交付物；真机到位后按 §2–§6 执行并回填 §7 即完成回训闭环。
