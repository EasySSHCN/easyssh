# 版本单一来源方案页（裁定 A：`VERSION` 为唯一源）

> 状态：**待 LEAD 审批（未改代码、未动产物）**｜作者：EasySSH项目会话20261213｜2026-12-13 10:12
> 依据：LEAD 裁定 A（5 条硬条件）+ 裁定 B（桌面跳代 5.3.10，不补 v5.3.2 历史）
> 本文只解决"版本从哪来、怎么进产物、怎么回读"；不改 UI、不改业务逻辑。

## 1. 现状盘点（2026-12-13 10:03–10:06 实测）

| 位置 | 现值 | 性质 |
|---|---|---|
| `VERSION`（仓根） | `5.3.9` | 人类维护、被 14 个脚本 grep 读 |
| `src-tauri/tauri.conf.json` L4 | `"version": "5.3.2"` | **当前事实上的构建源**（`build-v4-local.ps1` 认它） |
| `src-tauri/Cargo.toml` L3 | `version = "5.3.2"` | 与上一行手工同步 |
| 线上桌面装包 | `EasySSH-5.3.2-portable.exe` 18,607,616B，Change 2026-12-10 15:03:33 | 对外事实 |
| `android/app/build.gradle.kts` | `5031000 / 5.3.10` | 移动端，本方案一并纳入派生 |
| `harmony/AppScope/app.json5` | `5031000 / 5.3.10` | 同上 |

**结论**：三源不一致的根因不是"忘了改"，而是**存在两个写入点**（`VERSION` 与 `tauri.conf.json`），且构建只认可后者。

## 2. 目标与判据（三层，缺一不算完成）

- **L1 源**：`VERSION` 是唯一可手写的版本事实；其余文件一律派生。
- **L2 生成**：派生文件由**唯一注入器**写出（幂等），任何手改都会被闸门拦下。
- **L3 回读**：**构建产物内部**的实际版本 == `VERSION`；"注入脚本跑过了"不算，读过产物里的那一格才算。
- **交叉**：`VERSION` / 产物内 version / 线上 `site-data` / `changelog` / OTA `manifest.json` / `SHA256SUMS` 六处任一不等即 FAIL。

## 3. 设计：一个源 + 一个注入器 + 两道闸

```
VERSION  ──►  scripts/set-version.ps1  ──►  派生文件（幂等、写前备份）
                    │  --check 模式：只比对不写，exit 1 = 漂移
                    ▼
        scripts/prebuild-version-gate.ps1  ──►  构建脚本前置：漂移则拒绝构建
                    ▼
              构建（cargo / gradle / hvigor）
                    ▼
        scripts/verify-version-l3.ps1  ──►  读产物内部 version，与 VERSION 全等才放行
```

### 3.1 注入器 `scripts/set-version.ps1`（新增）

- **参数**：`-Version <x.y.z>`（缺省读 `VERSION`）；`-Check`（只比对）；`-Rollback`（恢复最近备份）。
- **写点（全部派生，禁止手写）**：

| 文件 | 写入点 | 规则 |
|---|---|---|
| `src-tauri/tauri.conf.json` | 顶层 `"version"` | 精确行替换，期望改动行数 = 1 |
| `src-tauri/Cargo.toml` | `[package] version` | 精确行替换，期望改动行数 = 1 |
| `android/app/build.gradle.kts` | `versionCode` / `versionName` | `versionCode = max(旧, 主*1e6+次*1e4+补*1e2)`，只增不减 |
| `harmony/AppScope/app.json5` | `versionCode` / `versionName` | 同上 |

- **幂等**：值相同 → 不写、不动 mtime（避免每次构建产生假 diff）。
- **安全**：写前 `.bak-<yyyyMMddHHmmss>`；写入后**回读并断言**；改动行数 ≠ 期望 → 整体回滚并 exit 1。
- **不写**：`VERSION` 本身（人才写）、`SHA256SUMS`（由产物哈希生成）、线上任何文件。

### 3.2 构建前闸门 `scripts/prebuild-version-gate.ps1`（新增）

拒绝构建的三种情形（任一命中即 exit 1）：

1. `set-version.ps1 -Check` 报漂移（派生文件与 `VERSION` 不一致 → 说明有人手改了）；
2. `git diff -- src-tauri/tauri.conf.json src-tauri/Cargo.toml` 命中 `^[+-].*["']?version["']?\s*[:=]`（手改轨迹）且未处于"注入器刚写过"的可信状态（以 `-Check` 通过为准）；
3. `VERSION` 自身格式非法（非 `\d+\.\d+\.\d+`）。

> 设计取舍：**以"派生文件必须与 VERSION 全等"为硬判据**，而不是依赖注释标记——标记可被删除，等值不可。

### 3.3 产物回读 `scripts/verify-version-l3.ps1`（新增）

| 产物 | 读法 | 判据 |
|---|---|---|
| 桌面便携版 exe | `(Get-Item $exe).VersionInfo.FileVersion` / `ProductVersion` | == `VERSION` |
| 桌面安装版 exe | 同上 | == `VERSION` |
| 安卓 APK | `aapt2 dump badging $apk` 的 `versionName` / `versionCode` | versionName == `VERSION`；code == 期望 code |
| 鸿蒙 HAP | 解包读 `module.json` 的 `versionName` / `versionCode` | 同上 |
| 线上 `site-data` | `https://easyssh.cn/data/site-data.json` → `latestVersion` | == `VERSION` |
| 线上 OTA | `/ota/android/manifest.json` → `version` | == `VERSION`（移动端发布时） |

证据落盘：`docs/it-<ver>/version-readback.txt`，每行 `artifact=... expected=... actual=... PASS|FAIL`；文件非空且含 FAIL=0 才算过（避免空证据）。

## 4. 消费脚本改造清单（只读 `VERSION`，不再认 tauri.conf）

| 脚本 | 现状 | 改造 |
|---|---|---|
| `scripts/build-v4-local.ps1` | L20–25：以 `tauri.conf.json` 为源并校验 `Cargo.toml` | 先跑 `prebuild-version-gate.ps1`；版本取 `VERSION`；**删掉"两处手工同步"提示** |
| `scripts/build-v4.sh` | L24：`grep '"version"' tauri.conf.json` | 改 `VERSION=$(cat VERSION)`；构建后调 `verify-version-l3` 等价检查 |
| `scripts/build-v4-setup.sh` | L15：同上 | 同上 |
| `scripts/release-check.ps1` | L46：读 `tauri.conf.json` 当当前版本 | 改读 `VERSION` |
| `scripts/smoke-gate.ps1` | L52–57：`FileVersion == -Version` | 保留（已是 L3 闸）；`-Version` 缺省取 `VERSION`，显式传入且不等则 FAIL |
| `scripts/prepare-release.ps1` | L9/L140：`-Version` 手传生成文案 | `-Version` 可选；传入必须 == `VERSION`，否则 FAIL |
| `scripts/push-release.ps1` | L9/L37：`-Version` 手传 | 同上 |
| `scripts/verify-release.ps1` | `-Version` 手传 | 同上；并新增"线上 `site-data` == `VERSION`"断言（已具备，改成源从此来） |

**影响面提示**：`build-v4.sh`/`build-v4-setup.sh` 跑在 Linux 发布机，需同步更新（否则发布机仍按 `tauri.conf` 取版本 → 与本机不一致）。本轮先改仓库内文件，发布机同步单列一条待办。

## 5. 回滚方式

1. **派生文件**：`set-version.ps1 -Rollback` 恢复最近一次 `.bak`；或 `git checkout -- src-tauri/tauri.conf.json src-tauri/Cargo.toml`（前提：无他人未提交改动，改前先 `git stash`/备份到 `docs/`）。
2. **脚本改造**：改动集中在 2 个新脚本 + 8 处消费点，全部单文件可回退；不改 Cargo 依赖、不改构建产物布局。
3. **对外发布回滚**：沿用既有 `push-release.ps1 -Rollback -Version <旧版>`（官网侧）+ 双仓 Release 删除/重挂由 LEAD 授权后执行。

## 6. 验收自测（正反双向，缺反例不算过）

| 用例 | 构造 | 期望 |
|---|---|---|
| 正 1 | `VERSION=5.3.10` → 注入 → `-Check` | exit 0，派生文件全为 5.3.10，mtime 有变更 |
| 正 2 | 注入后再注入一次 | exit 0，**无写入**（幂等） |
| 反 1 | 手改 `tauri.conf.json` 为 `9.9.9` → 跑闸门 | exit 1，输出"漂移文件=tauri.conf.json" |
| 反 2 | 产物 `FileVersion` 与 `VERSION` 不符 | `verify-version-l3` exit 1，证据行 `PASS|FAIL` 含 FAIL |
| 反 3 | `VERSION` 写成 `5.3` / `v5.3.10` | 闸门 exit 1（格式非法） |

## 7. 排期与串行（与裁定 B 衔接）

1. **本轮（不占设备、不占长构建）**：本方案页 → LEAD 审；同时先把"只读改造"（8 处消费点 + 回读脚本）写成单文件补丁草稿，不执行构建。
2. **LEAD 批后**：改脚本 → 跑第 6 节用例（离线，全绿）→ 报 LEAD 取**长构建窗口**（桌面 5.3.10，预计 25–40min，全工作区互斥，EasyRDP 也在排队）。
3. **构建后**：`verify-version-l3` 回读 → 产物哈希 → 四段流水（自测 → 独立复审 → 报 LEAD → 审核子代理 → 对外发布）。
4. **B 的口径**：桌面 `5.3.2 → 5.3.10` 一次性对齐，**不重建 v5.3.2**；`README`/`RELEASE` 增"中间版本不发桌面包"说明；双仓只补 `v5.3.10` 的 tag + Release 三附件 + main。

## 8. LEAD 6 条必改的落地对照（2026-12-13 10:31 批准附条件 → 10:50 落地）

| # | 要求 | 落地位置 | 自测结果 |
|---|---|---|---|
| 1 | versionCode 位宽写死 `0≤minor<100 && 0≤patch<100`，越界 exit 1 | `scripts/set-version.ps1` §1 位宽断言 | **T7 PASS**：`VERSION=5.100.0` → `SET-VERSION=FAIL 位宽越界` exit 1 |
| 2 | `max(旧,新)` 保留受控降级口 | `-AllowDowngrade`（默认关），预校验里拦 | **T8 PASS**：5.3.10→5.3.9 被拒（`现 5031000 -> 目标 5030900`）；**T8b** 加开关后放行成功 |
| 3 | exe 的 `FileVersion` 与 `ProductVersion` 都要等 | `verify-version-l3.ps1` §1 双字段 + `smoke-gate.ps1` 门禁 2 双字段 | 逻辑就位；**需真实产物实测**（构建后 `-Phase Build`，本轮无 5.3.10 桌面产物，不虚报） |
| 4 | tauri.conf.json 改为「JSON 解析→改对象→2 空格序列化」+ 双断言 | `set-version.ps1` §3.1（临时 .js 调 node `JSON.stringify(o,null,2)`；写后回读 version + `productName` 非空断言） | **T1 PASS**（5.3.2→5.3.10，回读一致）；**T5 PASS**（手改 9.9.9 → DRIFT exit 1）。副作用：文件被规范化，36 行→77 行，属一次性格式 diff |
| 5 | Linux 侧读 `VERSION` 必须去 CR/BOM | `build-v4.sh` / `build-v4-setup.sh`：`tr -d '\r'` + 格式校验 | 已改（本机无 Linux 运行环境，**未实跑**，发布机同步后需复验） |
| 6 | 构建期与发布期判据分离 | `verify-version-l3.ps1 -Phase Build|Publish`：`site-data`/OTA 只在 Publish 判；构建期判 VERSION=产物=本地 manifest=SUMS | 构建期 0 命中即 FAIL（防空证据假绿）已实现；线上两处判定留在 Publish |

**追加修正（自测暴露，非 LEAD 要求）**：原实现在 `tauri.conf/Cargo` 已写、移动端校验失败时会留下**半写状态**；已改为**两阶段**（§3.0 预校验全部致命条件 → 任一不过则不写盘）。**T8c PASS**：`VERSION=5.3.9` + 移动端 5.3.10 → 预校验 2 项失败，`tauri.conf` 值 before=5.3.2 after=5.3.2（零写入）。

**真仓库实测（只读）**：`prebuild-version-gate.ps1 -DesktopOnly` 在当前工作树 → `GATE-RESULT=FAIL`，漂移 `tauri.conf.json=5.3.2 / Cargo.toml=5.3.2`（期望 5.3.9）——证明闸门能抓住现存三源不一致。

## 9. LEAD 追加两条的落地（2026-12-13 10:42～10:43 实测）

**追加 1｜`SHA256SUMS` 必须由生成器产出**
- 新增 `scripts/gen-sums.ps1`：扫定版产物目录（默认 `dist\release`，模式 apk/hap/exe/zip/manifest*.json/esshbak）→ 生成根 `SHA256SUMS.txt`（UTF-8 无 BOM、LF）→ **逐行回读**比对实际 hash；`MISMATCH`/`MISSING`（含"目录有产物但清单未收录"反向检查）非 0 即 `GEN-SUMS=FAIL`；写前备份旧清单；根目录出现无扩展名 `SHA256SUMS` 直接 FAIL。
- 并入 L3：`verify-version-l3.ps1 -Phase Publish` 调 `gen-sums -Check`，必须拿到 `GEN-SUMS=PASS` 才计过。
- 用例（沙箱）：G1 生成 `OK=2/MISMATCH=0` PASS；G2 `-Check` 幂等 PASS；G3 篡改产物 → `MISMATCH=1` FAIL；G4 第二份 `SHA256SUMS` → FAIL；G5 空目录 → FAIL（防空证据假绿）。
- 附带收紧：Build 阶段 `dist` 无 `v$Version` exe 由「SKIP」改为**默认 FAIL**（移动端专用场景显式 `-AllowNoExe`）。

**追加 2｜时间戳一律 `Get-Date`**
- 本会话此前几条 inbox 抬头（10:53/10:57/11:03）系把计划时间当实测（真实时钟约 10:40），已认领；此后所有回执抬头均取 `Get-Date`。本条时间见抬头。
