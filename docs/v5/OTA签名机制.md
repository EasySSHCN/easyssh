# EasySSH v5 OTA 升级链路 Ed25519 签名机制（F-M1-01）

> 状态：已实现（5.0.0-alpha.1）；对应手册 §3.1 F-M1-01、S-OTA-01、S-OTA-05、S-OTA-06。

## 概述

升级包（ESSHENC1：AES-256-CTR + HMAC-SHA256）之外，升级清单（update manifest JSON）
新增 `ed25519` 签名字段，由发布机私钥对清单 exe 条目关键字段签名；客户端内嵌公钥
（编译期嵌入二进制）验签，验签失败拒绝下载与安装。对称主密钥泄露不再意味着可伪造
升级包。

## 密钥

| 项 | 值 |
|---|---|
| 算法 | Ed25519（ed25519-dalek 2.x，RFC 8032） |
| 私钥 | `docs/v5/update-sign-private.key`（32 字节种子 base64，**仅发布机持有，勿入库**——`.gitignore` 已排除） |
| 公钥（base64） | `XjWJX7593VwDhOElMMHAOnDWFWy71cgBkNXv/vERGHg=` |
| 公钥指纹（SHA-256 前 16 hex） | `48fa5a439c7dc385`（官网应公示一致值；设置页详情区展示） |
| 代码位置 | 公钥常量 `src-tauri/src/updater.rs` `OTA_PUBKEY_B64`；签名/验签共用 `crates/easyssh-core/src/ota_sign.rs` |

### 轮换流程（R4 应急预案）

1. 发布机：`essh-sign --keygen <新私钥文件>` 生成新密钥对；
2. 客户端：`updater.rs` 增加 `OTA_PUBKEY_B64_NEW`，过渡期双公钥验签（任一通过即可）；
3. 全量覆盖后移除旧公钥。

## 签名对象（规范化消息，协议 `ESSH-UPDATE-MANIFEST-SIG-V1`）

对以下字段构造的规范化字符串整体签名（间接覆盖安装包 SHA-256 摘要）：

```
ESSH-UPDATE-MANIFEST-SIG-V1
latestVersion=<v>
releasedAt=<r>
file=<f>
sha256=<小写摘要>
size=<字节数>
encUrl=<u>
```

清单字段：`"ed25519": "<64 字节签名的 base64>"`。
注意：`size`/`releasedAt` 若服务端留空或为 0，同样纳入签名（填什么签什么），客户端按清单原值重建消息验证。

## 工具（发布机）

```bash
cargo build -p easyssh --bin essh-sign          # 目标目录用 CARGO_TARGET_DIR=C:\temp\v5target
essh-sign --keygen <私钥文件>                    # 生成密钥对（勿覆盖已有私钥）
essh-sign sign <清单.json> <私钥文件> [--out 输出.json]
```

## 客户端行为（src-tauri/src/update_flow.rs）

1. `do_check`：信封解密得到清单后**立即验签**；签名无效 → 报"升级包签名校验失败，已中止安装"，本轮升级中止；
2. `do_download`：下载前复查验签状态，未通过拒绝下载；
3. `complete_upgrade`：改 .bak/顶替 exe 前**兜底复查**（解密后、替换前最后防线）。

## 兼容窗口（S-OTA-06）

`updater.rs` 常量 `OTA_SIG_STRICT = false`（alpha/beta 阶段）：清单无 `ed25519` 字段时
打警告日志并放行（v4 老通道 sync.js 未集成签名的过渡）。**5.0 正式版前改为 `true` 强制。**

## ESSHENC1 格式编号

本次未修改 ESSHENC1 头部（签名挂在清单而非包体），无需在附录 D 新增编号；
`wrap` 加密格式编号亦未变更（Argon2id 沿用 `wrap:v3`，见附录 D）。

## 待服务器侧配合（sync.js）

- 清单生成后调用 `essh-sign sign` 写入 `ed25519` 字段再下发；
- 官网公示公钥指纹 `48fa5a439c7dc385`；
- 签名服务自测包纳入冒烟门禁（附录 E 用例 4、8）。

## 附录：Ed25519 换钥防断代 runbook（R-20261209-001）

> 目标：把发布私钥从"旧钥"安全切换到"新钥"，全程**不出现任何一台客户端同时验不过任何公钥**（防断代）。
> 客户端双钥能力由 `updater.rs` 的 `OTA_PUBKEY_B64`（旧）+ `OTA_PUBKEY_B64_NEW`（新）提供：
> NEW 为空/未设置时自动退化为单钥模式（行为与双钥功能落地前完全兼容）；`verify_manifest_signature`
> 对公钥列表逐一尝试，**任一通过即 PASS，全部失败才 FAIL**；manifest 缺 `ed25519` 字段仍按 S-01
> 明确拒绝 + 手动下载指引（该行为不随换钥回退）。
> 红线：新私钥仅发布机持有（同 `update-sign-private.key` 纪律，勿入库、勿入发布包）；
> 服务器侧仅改 `tools/update-keys.json`（仓库内只读参考），线上以运维通道执行。

### 第 1 步：双钥版覆盖达标（前置：客户端双钥版已发布）

- **前置条件**：包含 `OTA_PUBKEY_B64_NEW` 双钥逻辑的客户端版本已发布并在更新通道可拉取。
- **操作**：观察更新通道安装量与活跃版本分布（check.php 下载票据/归因口径自估存量分布：
  按 `download_ticket` 下发记录与活跃心跳归因到版本号，估算"能验双钥的版本"占比）。
- **验证**：能验双钥的版本覆盖 ≥ 目标阈值（建议 ≥95% 存量活跃）才进入第 2 步；
  覆盖不足则继续等待旧版本自然升级，禁止跳步。
- **回滚**：此步只读观察，无需回滚；如双钥版本身出问题，走正常版本回退发布（旧单钥版仍在位）。

### 第 2 步：服务器 update-keys.json 补 masterPrevBase64 双字段（前置：第 1 步达标）

- **前置条件**：双钥版覆盖达标（第 1 步）；`tools/update-keys.json` 新旧 master 密钥材料齐备
  （新 master 由密钥管理员生成，与 Ed25519 新钥属于同一次"新 master"体系）。
- **操作**：在 `update-keys.json` 中同时填写 `masterKeyBase64`（新 master）与
  `masterPrevBase64`（旧 master）两个字段。check.php 的 `upd_master_keys` 逻辑已天然兼容
  双字段双候选路径（新 master 优先、旧 master 回退），无需改 check.php。
- **验证**：用旧 master 客户端（上一版）与双钥版客户端各请求一次 `/api/update/check`，
  两者均能解密信封拿到清单（双候选命中）；票据下发正常。
- **回滚**：恢复单字段形态（`masterPrevBase64` 置空/移除），即回到切前状态。

### 第 3 步：sync.js 换新 master 重密封静态信封（前置：第 2 步双字段生效）

- **前置条件**：第 2 步验证通过；sync.js 构建脚本可读取新 master。
- **操作**：sync.js 改用**新 master** 对静态信封与 `<file>.enc` 重密封（AES-256-GCM/CTR +
  HMAC 派生不变），并确认清单 `ed25519` 签名链路继续工作（本步不动 Ed25519 钥，仍旧钥签）。
- **验证**：双钥版客户端与旧 master 客户端（经 `masterPrevBase64` 回退）均能 check + 下载 +
  解密 + 验签全链路通过；官网指纹公示不变（`48fa5a439c7dc385`，旧钥仍有效）。
- **回滚**：sync.js 恢复旧 master 重密封并重新下发（旧 master 在第 4 步前始终是合法候选）。

### 第 4 步：观察期后 Ed25519 切新私钥重签 latest（前置：第 3 步全量流量走新 master）

- **前置条件**：第 3 步后观察期（建议 ≥1 个发布周期）内，升级链路日志无 master 解密失败、
  无验签失败告警；双钥版覆盖维持达标。
- **操作**：发布机用**新 Ed25519 私钥**重签 latest 清单（`essh-sign sign`）；构建下一版客户端
  时将 `OTA_PUBKEY_B64_NEW` 填入新公钥（或此后版本直接以新钥为 `OTA_PUBKEY_B64`、旧钥降级
  为过渡字段直至再下一版移除）。官网公示新公钥指纹（设置页详情区同步展示）。
- **验证**：双钥版客户端对重签后的 latest 验签通过（新钥命中）；篡改清单样本仍被拒绝；
  旧单钥客户端此时仍能靠旧钥通过（观察期内旧钥尚未移除前，旧签清单备份可应急重发）。
- **回滚**：latest 恢复旧私钥签名清单（旧钥仍在客户端列表内，验签立即恢复）；
  确认无需回滚后再进入"移除旧钥"收尾（另行小版本：旧公钥置空、`masterPrevBase64` 移除）。

### 死角备注

- exe 同目录残留 `update-keys.json` 的单钥死角（老客户端可能读到随包密钥）已随
  R-20261203-002（S-01）同窗发布消除：S-01 起客户端移除 exe 同目录密钥文件读取，
  部署形态不再携带密钥文件，本 runbook 无需处理该残留面。
