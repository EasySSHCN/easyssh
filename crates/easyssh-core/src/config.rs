//! config.json / config.key 读写（与 3.x 目录布局兼容）。
//! 3.x 布局：exe 同目录下 config.json / config.key(.enc/.bak) / keys/ / logs/。
//!
//! R-20261203-002/S-02（UPGRADE-PLAN §3.1 收口）：Windows 上 DEK 落盘为
//! `dpapi:<base64>` 文本格式（CryptProtectData 当前用户域包裹，与 EasyRDP-agent
//! dpapi.rs 同族形态）；读兼容三代格式——`dpapi:` 文本 → `ESSHDPAPI1` 旧二进制
//! DPAPI(v4.3.1) → 32B 裸 key(最旧，首次加载自动迁移，写前滚动备份)。
//! 非 Windows 保持现行为（0600 权限裸密钥文件），条件编译隔离。
use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use zeroize::Zeroizing;

use crate::crypto::{decrypt_secret, encrypt_secret};

pub const ENC_PREFIX: &str = "enc:v1:";

/* ========== 方案 §3.1③：秘密字段扩面（写入加密 / 读取解密·脱敏**同一张表**） ==========
 *
 * 表项 = `SecretField { path, scope }`：
 *   - `path` ：`"一级字段名"`，或 `"一级字段名.子字段名"`（只支持一层下钻）；
 *   - `scope`：槽位所在容器。`Session` = 每条 `sessions[]` 记录；`Settings` = config.json 的
 *              `settings` 段（**§3.1③b：settings 整段纳入**）。
 *
 * **同一张表 ≥ 两个消费者**：唯一遍历入口是 `for_each_secret_slot`，它按 scope 从本表取路径。
 * 写入加密（`ConfigStore::save`）、读取解密（`ConfigStore::load_with_dek`）、
 * 读取脱敏（`mask_config_secrets`）三者**全部**经它，因此：
 *   - 结构上不存在"加密用一张表、脱敏用另一张"的分叉；
 *   - settings 段**不另起表**，只是同一张表里 scope=Settings 的那几项。
 *
 * ---- 会话作用域（Session，8 项；§3.1③ 原表，逐项行为不变）----
 * 每一项都在仓库里有真实写入/读取点（行尾注 文件:行），未取证的字段一律不加：
 *   - password       ：net.rs:71（跳板凭据解析）、configstate.rs:247（主密码重置清空）、
 *                      ui/js/terminal.js:969（保存会话时写入）
 *   - passphrase     ：net.rs:73-77、configstate.rs:248、ui/js/terminal.js:972
 *   - proxy.password ：types.rs:14（ProxyCfg.password）、ui/js/settings.js:295（代理编辑写入）、
 *                      net.rs:191（SOCKS5 用户名/口令认证）、net.rs:233（HTTP CONNECT Proxy-Authorization）
 *                      —— 扩面前该字段**明文落盘**（旧 SECRET_FIELDS 只覆盖一级字段），本条即修复。
 *   - knock.key      ：knock.rs:47（KnockCfg.key，SPA 加密密钥）
 *   - knock.hmacKey  ：knock.rs:49（KnockCfg.hmac_key，落盘 camelCase = hmacKey）
 *   - gateway.password / gateway.token / gateway.otp：gateway.rs:57/58/61（GatewayCfg）
 *                      —— 原由 src-tauri 的 GW_SECRET_FIELDS（gateway.rs:574）在 configstate 层
 *                      单独加/解密；现收敛进本表。两处条目**同名同值**，且双方都带 `enc:v1:`
 *                      幂等守卫（gateway.rs:603-630 与本文件 crypt 分支），重复施加是空操作，
 *                      不会双重加密。备用网关 gateway.fallbacks[] 由遍历器额外下钻一层，同口径。
 *
 * 原 `KNOCK_SPA_SECRET_FIELDS = ["key", "hmacKey"]` 已**合并**进本表（展开为
 * `knock.key` / `knock.hmacKey`），不再单独维护：同一字段两张表容易漂移，合并后无重复项。
 *
 * ---- settings 作用域（Settings，2 项；§3.1③b 新增）----
 * 取证：`settings` 段此前**完全不受任何秘密表约束**——`src-tauri/src/configstate.rs:64-72` 的
 * `save_value` 只加密 `sessions`，于是 `settings.webdavCfg.password` 明文落盘
 * （写入点 ui/js/settings.js:425 取表单值 → :428 `appSettings.webdavCfg = cfg` → :446 saveSettings）。
 *   - webdavCfg.password：ui/js/settings.js:425（表单取值）/ :428+:446（随 saveSettings 落盘）；
 *                        src-tauri/src/backup_sync.rs:259-265（WebDavCfg.password field）/
 *                        :280-290（Basic 认证头拼装）—— WebDAV 口令，**secret**。
 *   - geoToken          ：src-tauri/src/geo.rs:16（文档）/ :95-104（读取：settings.geoToken 优先，
 *                        其次环境变量 EASYSSH_GEO_TOKEN）/ :193（缺失即报错）—— 接口 token
 *                        即凭据，**secret**。
 *
 * settings 段**刻意不纳入**的字段（完整分类见 `SETTINGS_NON_SECRET_KEYS`，共 21 项）：
 *   - webdavCfg.url / webdavCfg.username / webdavCfg.filename：地址与账号是公开信息（normal）；
 *     URL 中若内嵌 `user:pass@`，日志侧由 backup_sync.rs:661 的 `url_for_log` 脱敏，不靠加密。
 *   - sessionLogDir：是**目录路径**不是内容（path）——与下面 privateKey 同理，加密后主密码未
 *     解锁时密文会被当成路径传给文件 API（净风险 > 收益）。
 *   - knownHosts：主机指纹（公钥哈希），公开信息。quickCommands：本地快捷命令文本（非凭据）。
 *   - apiBase：接口基地址（normal）。
 *
 * 会话侧刻意**不纳入**的候选（同等取证口径）：
 *   - privateKey：会话记录里存的是**私钥文件路径**，不是私钥内容——ssh.rs:298-300 直接把该值
 *     交给 `russh_keys::load_secret_key(&key_path, ..)`；ui/index.html:342 输入框占位符为
 *     `C:\keys\id_rsa`；ui/js/terminal.js:889 用 `conv.privPath`。加密路径虽能往返解密，但主密码
 *     未解锁时密文会被当成文件路径使用（净风险 > 收益）；私钥内容本身不在 config.json（存 keys/）。
 *   - passwordEnc / passphraseEnc：只出现在导出脱敏白名单（ui/js/state.js:37、
 *     legacy-electron-v4/renderer.js:628），全仓库无写入点、无 Rust 读取点，信封格式未知——
 *     纳进来只会给不透明旧值再包一层，故不加。
 *   - preConnectCommand：本地预执行命令（要被 shell 执行，非凭据）。
 *   - expectedFingerprint / username / knock.openPorts / knock.sequence 等：公开信息。
 *
 * 方案原文另提两项（docs/v4-升级设计方案.md:96）在本项目**条件不成立**：
 *   「私钥文件内容（若选择存库）」——本项目私钥落 keys/ 目录 + DPAPI，不进 config.json；
 *   「自定义宏中的敏感变量」——宏序列存 localStorage（ui/js/macros.js:14 `easyssh.macros`），不进 config.json。
 */
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SecretScope {
    /// 每条 `sessions[]` 记录（一级字段，或 gateway/knock/proxy 一层下钻）
    Session,
    /// config.json 的 `settings` 段
    Settings,
}

/// 秘密字段表项：路径 + 作用域（同一张表服务两处容器）
#[derive(Debug, Clone, Copy)]
pub struct SecretField {
    pub path: &'static str,
    pub scope: SecretScope,
}

const SECRET_FIELDS: [SecretField; 10] = [
    /* ---- Session（8 项，§3.1③ 原表，行为不变）---- */
    SecretField { path: "password", scope: SecretScope::Session },
    SecretField { path: "passphrase", scope: SecretScope::Session },
    SecretField { path: "proxy.password", scope: SecretScope::Session },
    SecretField { path: "knock.key", scope: SecretScope::Session },
    SecretField { path: "knock.hmacKey", scope: SecretScope::Session },
    SecretField { path: "gateway.password", scope: SecretScope::Session },
    SecretField { path: "gateway.token", scope: SecretScope::Session },
    SecretField { path: "gateway.otp", scope: SecretScope::Session },
    /* ---- Settings（2 项，§3.1③b 新增）---- */
    SecretField { path: "webdavCfg.password", scope: SecretScope::Settings },
    SecretField { path: "geoToken", scope: SecretScope::Settings },
];

/// 按作用域枚举秘密字段路径（**只读视图，数据源就是上面那张表**）。
/// 供脱敏/测试/诊断使用；**不要在别处重新声明一份路径列表**（那会让加密与脱敏分叉）。
pub fn secret_paths(scope: SecretScope) -> impl Iterator<Item = &'static str> {
    SECRET_FIELDS
        .iter()
        .filter(move |f| f.scope == scope)
        .map(|f| f.path)
}

/// `settings` 段的**非秘密字段全清单**；与 `secret_paths(Settings)` 合起来 = settings 整段分类。
///
/// 格式：`(字段路径, "分类 · 证据(文件:行)")`，分类取值：
///   - `normal`：地址 / 用户名 / 开关 / 间隔 / 文案 / 指纹等公开信息；
///   - `path`  ：**文件或目录路径**（不是内容）——不得加密，否则主密码未解锁时密文会被当路径用。
///
/// 这份清单同时是 `tests/settings_secrets.rs` 防漏测试的**显式 allow-list**：将来有人给 settings
/// 加了 `/pass|token|secret|apikey|key/i` 命中的新键，却既没登记进秘密表、也没登记进这里，
/// 那条测试会红（见该文件 ④）。
pub const SETTINGS_NON_SECRET_KEYS: [(&str, &str); 21] = [
    ("fontFamily", "normal · ui/js/settings.js:136 写 / :97 回填"),
    ("fontSize", "normal · ui/js/settings.js:137"),
    ("encoding", "normal · ui/js/settings.js:138"),
    ("theme", "normal · ui/js/settings.js:139（终端皮肤名）"),
    ("theme2", "normal · ui/js/settings.js:141、ui/js/palette.js:100（深浅 UI 主题）"),
    ("scrollback", "normal · ui/js/settings.js:143（回滚行数）"),
    ("copyOnSelect", "normal · ui/js/settings.js:144（开关）"),
    ("sessionLogEnabled", "normal · ui/js/settings.js:145（开关）"),
    ("sessionLogDir", "path · ui/js/settings.js:146（目录路径，非内容）"),
    ("lang", "normal · ui/js/settings.js:148（界面语言）"),
    ("statsEnabled", "normal · ui/js/settings.js:150、src-tauri/src/stats.rs:195（开关）"),
    ("quickCommands", "normal · ui/js/settings.js:183-185（本地快捷命令文本）"),
    ("termRenderer", "normal · ui/js/settings.js:367（渲染器选择）"),
    ("cursorStyle", "normal · ui/js/settings.js:368（光标样式）"),
    ("cursorBlink", "normal · ui/js/settings.js:369（开关）"),
    ("taskbarPinDismissed", "normal · ui/js/main.js:224（「不再提示」标记）"),
    ("webdavCfg.url", "normal · ui/js/settings.js:423（服务器地址）"),
    ("webdavCfg.username", "normal · ui/js/settings.js:424（账号名）"),
    ("webdavCfg.filename", "normal · ui/js/settings.js:426（远端文件名）"),
    ("knownHosts", "normal · src-tauri/src/configstate.rs:144-147 写 / :134 读（主机指纹）"),
    ("apiBase", "normal · src-tauri/src/lib.rs:989（接口基地址）"),
];

/// 脱敏掩码：导出/日志/只读回显用的固定占位。空值保持空值（不制造"这里有凭据"的假象）。
pub const SECRET_MASK: &str = "***";

/* ================= 方案 §4.1③：config.json 顶层 schemaVersion + 迁移链 =================
 *
 * 版本语义（落盘字段名 `schemaVersion`，整数，位于 config.json 顶层）：
 *   - 缺字段 / 非数字 / 0：一律按 **1**（历史文件：3.x / 4.x / 5.0~5.3 产出的 config.json 均无该字段）
 *     —— 向后兼容是硬要求：缺字段绝不能导致解析失败；
 *   - 1 → 2：真实字段迁移（见 migrate_v1_to_v2）；
 *   - > CURRENT_SCHEMA_VERSION：显式错误并按原样保留磁盘文件（不静默降级、不改写）。
 *
 * 为什么版本号不放进 `Config` 结构体而是按文件（Value）处理：
 *   `Config { sessions, settings }` 是 src-tauri 侧仍在用的结构体字面量
 *   （src-tauri/src/configstate.rs:70），加字段会破坏该调用点的编译；
 *   schemaVersion 属于「文件格式」元数据，按顶层 Value 读写足以表达语义，
 *   且迁移链天然需要对整棵 JSON 树操作（未来步骤可能要搬动任意键）。
 */
/// 当前支持的最新配置 schema 版本（config.json 顶层 `"schemaVersion"`）。
pub const CURRENT_SCHEMA_VERSION: u32 = 2;
/// 无 `schemaVersion` 字段的历史配置按此版本处理。
pub const LEGACY_SCHEMA_VERSION: u32 = 1;

/// 一次迁移链执行的结果（供日志与单测断言；业务侧只看 `Config` 数据本身）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SchemaMigration {
    /// 迁移前版本（缺字段 = 1）
    pub from: u32,
    /// 迁移后版本（= CURRENT_SCHEMA_VERSION）
    pub to: u32,
    /// 逐步字段变更描述（空 = 仅版本号提升）
    pub changes: Vec<String>,
}

impl SchemaMigration {
    /// 是否发生了版本变化（false = 已是当前版本，无需写回，保证幂等）
    pub fn migrated(&self) -> bool {
        self.from != self.to
    }
}

/// 读取顶层 schemaVersion：缺字段/非数字/0/非法数值一律回落到 1（向后兼容入口）。
pub fn read_schema_version(root: &Value) -> u32 {
    match root.get("schemaVersion") {
        Some(Value::Number(n)) => match n.as_u64() {
            // 0 视为「未知的更老文件」，按历史版本 1 处理（与缺字段同口径）
            Some(0) => LEGACY_SCHEMA_VERSION,
            Some(v) if v <= u32::MAX as u64 => v as u32,
            _ => LEGACY_SCHEMA_VERSION, // 负数/小数/超出 u32：按历史文件处理，不因此报错
        },
        _ => LEGACY_SCHEMA_VERSION, // 缺字段、null、字符串等：按 1
    }
}

/// 按序执行迁移链，把 `root`（config.json 顶层对象）升级到 `CURRENT_SCHEMA_VERSION`，
/// 并把 `schemaVersion` 写回 `root`。幂等：已是当前版本时不产生任何字段变更。
pub fn migrate_config_value(root: &mut Value) -> Result<SchemaMigration, String> {
    if !root.is_object() {
        return Err("config.json 顶层必须是对象({ ... })，无法执行 schema 迁移".into());
    }
    let from = read_schema_version(root);
    // 未来版本保护：显式报错（含实际版本号），绝不静默降级/截断
    if from > CURRENT_SCHEMA_VERSION {
        return Err(format!(
            "config.json 的 schemaVersion={from} 高于本版本支持的最高版本 {CURRENT_SCHEMA_VERSION}，已拒绝加载（请升级 EasySSH；本版本不会降级改写该配置文件）"
        ));
    }
    let mut version = from;
    let mut changes: Vec<String> = Vec::new();
    while version < CURRENT_SCHEMA_VERSION {
        let step = match version {
            1 => migrate_v1_to_v2(root)?,
            other => {
                return Err(format!(
                    "缺少 schemaVersion={other} → {} 的迁移函数，已拒绝加载",
                    other + 1
                ))
            }
        };
        changes.extend(step);
        version += 1;
    }
    if let Some(obj) = root.as_object_mut() {
        obj.insert("schemaVersion".into(), json!(CURRENT_SCHEMA_VERSION));
    }
    Ok(SchemaMigration {
        from,
        to: CURRENT_SCHEMA_VERSION,
        changes,
    })
}

/// **v1 → v2 的真实字段迁移**：会话记录里的历史字段名 `user` → `username`。
///
/// 依据（仓库内三处现存兼容代码即为历史证据）：
///   - `src-tauri/src/types.rs:29-34`：`#[serde(alias = "username")] pub user` 及
///     「`username`: 3.x 字段名」的注释；
///   - `src-tauri/src/net.rs:62`：`rec_str(s, &["username", "user"])`；
///   - `src-tauri/src/configstate.rs:87`：`.or_else(|| rec.get("user"))`。
/// 即：老配置把登录用户写成 `user`，现行 UI/后端键名为 `username`（`sessKey` 等）。
/// 迁移动作：`user` 非空且 `username` 缺失/为空 → 复制到 `username`；随后删除 `user`
/// 旧键（两处并存会导致「改了一处另一处仍是旧值」的隐性 bug）。
/// 只搬非敏感字段，不触碰 `SECRET_FIELDS` 表里的任何字段（password/passphrase、proxy.password、
/// knock.key/hmacKey、gateway.password/token/otp）。
fn migrate_v1_to_v2(root: &mut Value) -> Result<Vec<String>, String> {
    let mut renamed = 0usize;
    let mut dropped = 0usize;
    if let Some(arr) = root.get_mut("sessions").and_then(|v| v.as_array_mut()) {
        for rec in arr.iter_mut() {
            let Some(obj) = rec.as_object_mut() else { continue };
            let legacy_user = obj
                .get("user")
                .and_then(|v| v.as_str())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            let has_username = obj
                .get("username")
                .and_then(|v| v.as_str())
                .map(|s| !s.trim().is_empty())
                .unwrap_or(false);
            if let Some(u) = legacy_user {
                if !has_username {
                    obj.insert("username".into(), json!(u));
                    renamed += 1;
                }
            }
            if obj.remove("user").is_some() {
                dropped += 1;
            }
        }
    }
    let mut changes = Vec::new();
    if renamed > 0 {
        changes.push(format!("sessions[].user → username（{renamed} 条）"));
    }
    if dropped > renamed {
        changes.push(format!(
            "清理冗余 sessions[].user（已存在 username 的 {} 条）",
            dropped - renamed
        ));
    }
    Ok(changes)
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Config {
    #[serde(default)]
    pub sessions: Value,
    #[serde(default)]
    pub settings: Value,
}

pub struct ConfigStore {
    pub dir: PathBuf, // exe 同目录（3.x 兼容布局根）
}

impl ConfigStore {
    pub fn new(dir: PathBuf) -> Self {
        Self { dir }
    }
    pub fn config_file(&self) -> PathBuf {
        self.dir.join("config.json")
    }
    pub fn key_file(&self) -> PathBuf {
        self.dir.join("config.key")
    }
    pub fn key_enc_file(&self) -> PathBuf {
        self.dir.join("config.key.enc")
    }
    pub fn key_bak_file(&self) -> PathBuf {
        self.dir.join("config.key.bak")
    }
    pub fn keys_dir(&self) -> PathBuf {
        self.dir.join("keys")
    }

    /// 主密钥 DEK：不存在 config.key.enc 时从 config.key 读取(缺失则生成)
    /// R-20261203-002/S-02 安全收口：Windows 上 config.key 落盘用 `dpapi:<base64>`
    /// 文本格式（CryptProtectData 当前用户域 + 应用熵绑定）——拷贝
    /// config.json+config.key 到其他用户/机器无法再解密保存的密码。
    /// 读兼容三代格式：dpapi: 文本 → ESSHDPAPI1 旧二进制 DPAPI（读到后透明迁移新
    /// 文本格式）→ 32B 裸 key（写前滚动备份后迁移）；DPAPI 在本机解不开
    /// （换用户/换机器）时明确报错并指引导出 .esshbak 便携备份，绝不静默重新生成。
    /// 返回 `Zeroizing<Vec<u8>>`（drop 自动清零）。
    pub fn secret_key(&self) -> Result<Zeroizing<Vec<u8>>, String> {
        let f = self.key_file();
        if let Ok(raw) = fs::read(&f) {
            // 1) 新格式：`dpapi:<base64>` 文本
            if raw.starts_with(dpapi::DPAPI_TEXT_PREFIX.as_bytes()) {
                let text = String::from_utf8_lossy(&raw);
                let k = dpapi::unprotect_text(text.trim())
                    .map_err(|_| key_bound_error())?;
                if k.len() != 32 {
                    return Err(format!("config.key 解出的密钥长度异常({} != 32)", k.len()));
                }
                return Ok(Zeroizing::new(k));
            }
            // 2) v4.3.1 旧二进制 DPAPI（ESSHDPAPI1）——读兼容并顺手迁移到新文本格式
            if raw.starts_with(dpapi::MAGIC) {
                let k = dpapi::unwrap_file_bytes(&raw).ok_or_else(key_bound_error)?;
                if k.len() != 32 {
                    return Err(format!("config.key 解出的密钥长度异常({} != 32)", k.len()));
                }
                // 迁移失败不影响本次使用（下次加载再试）
                if let Err(e) = self.migrate_key_to_dpapi_text(&k) {
                    eprintln!("[config] config.key 旧 DPAPI 格式迁移失败(下次重试): {e}");
                }
                return Ok(Zeroizing::new(k));
            }
            // 3) 旧裸 32B key——写前滚动备份后迁移为 DPAPI 包裹
            if raw.len() == 32 {
                let k = raw;
                if let Err(e) = self.migrate_key_to_dpapi_text(&k) {
                    eprintln!("[config] 裸 config.key 自动迁移 DPAPI 失败(下次重试): {e}");
                }
                return Ok(Zeroizing::new(k));
            }
            return Err(format!(
                "config.key 格式无效({} 字节，既非 dpapi: 包裹也非 32 字节裸密钥)，已拒绝使用",
                raw.len()
            ));
        }
        // 不存在：生成新 key。Windows 写 dpapi: 文本（DPAPI 失败直接报错，绝不落裸 key）；
        // 非 Windows 保持现行为：0600 权限裸密钥文件。
        let mut k = vec![0u8; 32];
        use rand::RngCore;
        rand::thread_rng().fill_bytes(&mut k);
        let data = dpapi::protect_text_to_bytes(&k)?;
        write_key_file_bytes(&f, &data).map_err(|e| format!("写入 config.key 失败: {e}"))?;
        Ok(Zeroizing::new(k))
    }

    /// S-02：旧裸 key / 旧二进制 DPAPI 首次加载自动迁移为 `dpapi:<base64>` 文本格式。
    /// 写前滚动备份原文件（config.key.bak.1 ~ .bak.5，与 config.json 同策略），
    /// 老配置零手工动作。非 Windows 无迁移（保持裸 key 现行为）。
    fn migrate_key_to_dpapi_text(&self, key: &[u8]) -> Result<(), String> {
        let data = dpapi::protect_text_to_bytes(key)?;
        rotate_backups(&self.key_file(), "bak", 5);
        write_key_file_bytes(&self.key_file(), &data)
    }

    /// v4.3.1：主密码关闭还原 config.key 时同样走 DPAPI 保护（与 secret_key 格式一致）
    pub fn write_key_file(&self, key: &[u8]) -> Result<(), String> {
        let data = dpapi::protect_text_to_bytes(key)?;
        write_key_file_bytes(&self.key_file(), &data)
    }

    /// 统一「取 DEK」入口（与 3.x getDek 一致）：
    /// 启用主密码且未解包 → Err(需解锁)；否则读/生成 config.key。
    pub fn get_dek(&self, unwrapped: Option<&[u8]>) -> Result<Zeroizing<Vec<u8>>, String> {
        if let Some(k) = unwrapped {
            return Ok(Zeroizing::new(k.to_vec()));
        }
        if self.key_enc_file().exists() {
            return Err("主密码未解锁".into());
        }
        self.secret_key()
    }

    pub fn masterpw_enabled(&self) -> bool {
        self.key_enc_file().exists()
    }

    pub fn load(&self) -> Result<Config, String> {
        self.load_with_dek(None)
    }

    /// dek: 已解包的 DEK（主密码解锁后由调用方传入）。None 时：
    ///   - 未启用主密码 → 用 config.key 解密；
    ///   - 已启用主密码但未解锁 → 字段保持密文原样返回（绝不破坏数据，渲染端解锁后重新拉取）。
    pub fn load_with_dek(&self, dek: Option<&[u8]>) -> Result<Config, String> {
        // v4.3.1 健壮性：主文件缺失/为空/损坏时依次回退 bak.1~bak.5，全部无效则按空配置启动
        let mut raw = None;
        let mut from_main = false; // 只有主文件才允许 schema 迁移回写（bak 回退时不落盘）
        let candidates = std::iter::once(self.config_file())
            .chain((1..=5).map(|i| self.dir.join(format!("config.json.{}.{}", "bak", i))));
        for (idx, path) in candidates.enumerate() {
            if let Ok(s) = fs::read_to_string(&path) {
                let trimmed = s.trim();
                if !trimmed.is_empty() && serde_json::from_str::<serde_json::Value>(trimmed).is_ok() {
                    raw = Some(s);
                    from_main = idx == 0;
                    break;
                }
            }
        }
        let raw = raw.unwrap_or_else(|| "{}".into());
        // 方案 §4.1③：先按顶层 Value 跑 schema 迁移链（缺字段=1，>CURRENT=显式拒绝），
        // 再把已升级的 JSON 反序列化为 Config——缺 schemaVersion 的历史文件不会解析失败。
        let mut root: Value =
            serde_json::from_str(&raw).map_err(|e| format!("config.json 解析失败: {e}"))?;
        let migration = migrate_config_value(&mut root)?;
        if migration.migrated() {
            eprintln!(
                "[config] schema 迁移 v{} → v{}：{}",
                migration.from,
                migration.to,
                if migration.changes.is_empty() {
                    "无字段变更(仅版本号提升)".to_string()
                } else {
                    migration.changes.join("；")
                }
            );
            // 写回升级后的 schemaVersion + 字段（失败不影响本次加载，下次加载重试）
            if from_main {
                if let Err(e) = self.persist_migrated(&root) {
                    eprintln!("[config] schema 迁移写回失败(下次加载重试): {e}");
                }
            }
        }
        let mut cfg: Config =
            serde_json::from_value(root).map_err(|e| format!("config.json 解析失败: {e}"))?;
        let effective = match dek {
            Some(k) => Some(Zeroizing::new(k.to_vec())),
            None => match self.get_dek(None) {
                Ok(k) => Some(k),
                Err(_) => None,
            },
        };
        if let Some(dek) = &effective {
            // §3.1③b：读取解密同时覆盖 `sessions[]` 与 `settings`（同一遍历入口）。
            // 读路径对**明文原样保留**（apply_crypt 只处理 `enc:v1:` 前缀），
            // 因此老版本落盘的明文 settings.webdavCfg.password 照旧可用。
            decrypt_config_secrets(&mut cfg.sessions, &mut cfg.settings, |v| decrypt_secret(v, dek));
        }
        Ok(cfg)
    }

    /// 方案 §4.1③：读磁盘上 config.json 的 schemaVersion（缺失 = 1；文件缺失/损坏 = None）。
    /// 仅供诊断与测试断言，不参与业务逻辑。
    pub fn schema_version_on_disk(&self) -> Option<u32> {
        let raw = fs::read_to_string(self.config_file()).ok()?;
        let root: Value = serde_json::from_str(&raw).ok()?;
        root.as_object().map(|_| read_schema_version(&root))
    }

    /// 方案 §4.1③：把迁移后的整棵 JSON 写回主文件。
    /// 与 `save()` 的顺序差异（此处先滚动备份再写）：迁移要保留**迁移前**的旧格式文件
    /// 到 `config.json.bak.1`，否则旧 schema 一旦被覆盖就无法回滚。
    fn persist_migrated(&self, root: &Value) -> Result<(), String> {
        let data = serde_json::to_string_pretty(root).map_err(|e| e.to_string())?;
        if self.config_file().exists() {
            rotate_backups(&self.config_file(), "bak", 5);
        }
        write_file_atomic(&self.config_file(), data.as_bytes())
            .map_err(|e| format!("写入 config.json 失败: {e}"))
    }

    pub fn save(&self, cfg: &mut Config, unwrapped: Option<&[u8]>) -> Result<(), String> {
        let dek = self.get_dek(unwrapped)?;
        // §3.1③b：写入加密同时覆盖 `sessions[]` 与 `settings`（同一遍历入口、同一张表）。
        // 幂等守卫保证已加密值不会被二次包裹（settings 在 UI 里密文往返也安全）。
        encrypt_config_secrets(&mut cfg.sessions, &mut cfg.settings, |v| encrypt_secret(v, &dek));
        // 方案 §4.1③：落盘一律写当前 schemaVersion（save 是「写入当前格式」的唯一出口，
        // 因此不存在把已迁移配置写回旧版本号的路径——不降级）。
        let data = serde_json::to_string_pretty(&json!({
            "schemaVersion": CURRENT_SCHEMA_VERSION,
            "sessions": cfg.sessions,
            "settings": cfg.settings,
        })).map_err(|e| e.to_string())?;
        // v4.3.0 健壮性强化：原子写（tmp→rename，杜绝半写损坏）+ 滚动备份（保留最近 5 份）
        write_file_atomic(&self.config_file(), data.as_bytes())
            .map_err(|e| format!("写入 config.json 失败: {e}"))?;
        rotate_backups(&self.config_file(), "bak", 5);
        Ok(())
    }
}

/// 拆一条表项为（容器路径, 字段名）：无 `.` = 一级字段（容器 = 节点本身）。
fn split_secret_path(path: &str) -> (&str, &str) {
    match path.rfind('.') {
        Some(i) => (&path[..i], &path[i + 1..]),
        None => ("", path),
    }
}

/// **唯一解析器**：在单个节点（一条会话记录 / 整个 settings 对象）内按 `scope` 取槽位。
/// 路径全部来自 `SECRET_FIELDS`（同一张表），不存在的键不创建、非字符串槽位跳过。
/// 会话作用域额外下钻一层 `gateway.fallbacks[]`（备用网关同口径，§3.1③ 原行为）。
fn for_each_secret_slot_in(node: &mut Value, scope: SecretScope, f: &mut impl FnMut(&mut String)) {
    for field in SECRET_FIELDS {
        if field.scope != scope {
            continue;
        }
        let (container, key) = split_secret_path(field.path);
        if container.is_empty() {
            if let Some(Value::String(v)) = node.get_mut(key) {
                f(v);
            }
            continue;
        }
        if let Some(child) = node.get_mut(container) {
            if let Some(Value::String(v)) = child.get_mut(key) {
                f(v);
            }
        }
        if scope == SecretScope::Session && container == "gateway" {
            if let Some(fbs) = node
                .get_mut("gateway")
                .and_then(|g| g.get_mut("fallbacks"))
                .and_then(|x| x.as_array_mut())
            {
                for fb in fbs.iter_mut() {
                    if let Some(Value::String(v)) = fb.get_mut(key) {
                        f(v);
                    }
                }
            }
        }
    }
}

/// **唯一遍历入口**（表驱动，加解密与脱敏共用）：
/// 同一张 `SECRET_FIELDS` 表同时驱动 `sessions[]`（每记录一次）与 `settings`（一次）两处容器。
/// 加密、解密、脱敏都只经这里取槽位——**settings 段与 sessions 段不存在分叉实现**。
fn for_each_secret_slot(sessions: &mut Value, settings: &mut Value, mut f: impl FnMut(&mut String)) {
    if let Some(arr) = sessions.as_array_mut() {
        for rec in arr.iter_mut() {
            for_each_secret_slot_in(rec, SecretScope::Session, &mut f);
        }
    }
    for_each_secret_slot_in(settings, SecretScope::Settings, &mut f);
}

/// 单槽位的加/解密策略（`ENC_PREFIX` 幂等守卫）：
/// decrypt=true **只**处理密文——明文原样保留（老配置/旧备份升级后仍可读，见 test ③）；
/// decrypt=false **只**加密"非空且尚未加密"的值——重复调用内容不变。
fn apply_crypt(v: &mut String, decrypt: bool, f: &impl Fn(&str) -> Result<String, String>) {
    let starts_enc = v.starts_with(ENC_PREFIX);
    let hit = if decrypt { starts_enc } else { !v.is_empty() && !starts_enc };
    if hit {
        if let Ok(out) = f(v.as_str()) {
            *v = out;
        }
    }
}

/// 全配置加/解密：`sessions[]` + `settings` 一次过（同一遍历入口、同一张表）。
fn crypt_config_secrets(
    sessions: &mut Value,
    settings: &mut Value,
    decrypt: bool,
    f: &impl Fn(&str) -> Result<String, String>,
) {
    for_each_secret_slot(sessions, settings, |v| apply_crypt(v, decrypt, f));
}

fn decrypt_config_secrets(
    sessions: &mut Value,
    settings: &mut Value,
    f: impl Fn(&str) -> Result<String, String>,
) {
    crypt_config_secrets(sessions, settings, true, &f);
}

fn encrypt_config_secrets(
    sessions: &mut Value,
    settings: &mut Value,
    f: impl Fn(&str) -> Result<String, String>,
) {
    crypt_config_secrets(sessions, settings, false, &f);
}

/// 会话单容器的薄封装（**仅单测使用**；内部仍走同一遍历入口，不复制加密/脱敏策略）。
/// 生产链路统一用 `crypt_config_secrets`（sessions + settings 一次过）。
#[cfg(test)]
fn crypt_sessions_secrets(
    sessions: &mut Value,
    decrypt: bool,
    f: &impl Fn(&str) -> Result<String, String>,
) {
    let mut none = Value::Null;
    crypt_config_secrets(sessions, &mut none, decrypt, f);
}

#[cfg(test)]
fn decrypt_sessions_secrets(sessions: &mut Value, f: impl Fn(&str) -> Result<String, String>) {
    crypt_sessions_secrets(sessions, true, &f);
}

#[cfg(test)]
fn encrypt_sessions_secrets(sessions: &mut Value, f: impl Fn(&str) -> Result<String, String>) {
    crypt_sessions_secrets(sessions, false, &f);
}

/// 读取侧脱敏（**全配置**）：秘密字段整条替换为 `SECRET_MASK`（空值保持空值，
/// 不制造"这里有凭据"的假象）。与加解密共用 `SECRET_FIELDS` + `for_each_secret_slot`——
/// 扩面一处生效、脱敏自动跟随，不会出现"新字段只加密不脱敏"的漏面。
/// 供导出/日志/只读回显等场景调用。
pub fn mask_config_secrets(sessions: &mut Value, settings: &mut Value) {
    for_each_secret_slot(sessions, settings, |v: &mut String| {
        if !v.is_empty() {
            *v = SECRET_MASK.to_string();
        }
    });
}

/// 只脱敏 `settings` 段（只读回显 settings / 导出诊断时用）
pub fn mask_settings_secrets(settings: &mut Value) {
    let mut none = Value::Null;
    mask_config_secrets(&mut none, settings);
}

/// 只脱敏 `sessions[]`（保留既有公开 API；实现走同一遍历入口）
pub fn mask_sessions_secrets(sessions: &mut Value) {
    let mut none = Value::Null;
    mask_config_secrets(sessions, &mut none);
}

/// 生成 3.x 风格 config.key（32 随机字节）
pub fn generate_dek() -> Vec<u8> {
    use rand::RngCore;
    let mut k = vec![0u8; 32];
    rand::thread_rng().fill_bytes(&mut k);
    k
}

pub fn write_file_atomic(p: &Path, data: &[u8]) -> Result<(), String> {
    let mut tmp = p.as_os_str().to_os_string();
    tmp.push(".tmp");
    let tmp = PathBuf::from(tmp);
    {
        use std::io::Write;
        let mut f = fs::File::create(&tmp).map_err(|e| e.to_string())?;
        f.write_all(data).map_err(|e| e.to_string())?;
        f.sync_all().map_err(|e| e.to_string())?;
    }
    fs::rename(&tmp, p).map_err(|e| e.to_string())
}

/// 滚动备份：写入成功后调用，`config.json.bak.5←4←3←2←1←当前`，超出 keep 份的删除。
/// ext 为 "bak"，产物为 config.json.bak.1 ~ .N。
fn rotate_backups(p: &Path, ext: &str, keep: u32) {
    let bak = |n: u32| -> PathBuf {
        let mut s = p.as_os_str().to_os_string();
        s.push(format!(".{}.{}", ext, n));
        PathBuf::from(s)
    };
    let old = bak(keep);
    if old.exists() {
        let _ = fs::remove_file(&old);
    }
    for n in (1..keep).rev() {
        let _ = fs::rename(bak(n), bak(n + 1));
    }
    let _ = fs::copy(p, bak(1));
}

/* ---------- config.key DPAPI 绑定（R-20261203-002/S-02 收口） ----------
 * 新写入格式（Windows）：`dpapi:<base64(CryptProtectData(...))>` 单行文本——
 * 与 EasyRDP-agent src/dpapi.rs 同族形态（CryptProtectData 当前用户域 + 应用熵绑定）。
 * 读兼容（三代）：dpapi: 文本（新）→ "ESSHDPAPI1\n"+原始密文（v4.3.1 旧二进制）
 * → 32B 裸 key（最旧，secret_key 读到后自动迁移）。熵沿用 v4.3.1 定义，
 * 新旧格式同熵同用户域密钥，迁移零数据风险。 */
pub mod dpapi {
    /// 新文本格式前缀
    pub const DPAPI_TEXT_PREFIX: &str = "dpapi:";
    /// v4.3.1 旧二进制格式前缀（仅读兼容；新写入一律 dpapi: 文本）
    pub const MAGIC: &[u8] = b"ESSHDPAPI1\n";
    #[cfg(windows)]
    const ENTROPY: &[u8] = b"EasySSH v4 config.key binding";

    /// 打包为可落盘字节：Windows → `dpapi:<base64>` 文本行；非 Windows → 原样裸 key
    /// （现行为不变，0600 权限由 write_key_file_bytes 设置）。
    pub fn protect_text_to_bytes(key: &[u8]) -> Result<Vec<u8>, String> {
        #[cfg(windows)]
        {
            let text = format!("{DPAPI_TEXT_PREFIX}{}", b64e_std(&protect(key)?));
            Ok(text.into_bytes())
        }
        #[cfg(not(windows))]
        {
            Ok(key.to_vec())
        }
    }

    /// 解 `dpapi:<base64>` 文本；失败返回 Err（调用方包装为便携包指引文案）
    pub fn unprotect_text(text: &str) -> Result<Vec<u8>, String> {
        let b64 = text
            .trim()
            .strip_prefix(DPAPI_TEXT_PREFIX)
            .ok_or_else(|| format!("config.key 密文前缀无效（期望 {DPAPI_TEXT_PREFIX:?}）"))?;
        #[cfg(windows)]
        {
            let raw = b64d_std(b64).map_err(|e| format!("config.key 密文 base64 解码失败: {e}"))?;
            unprotect(&raw)
        }
        #[cfg(not(windows))]
        {
            let _ = b64;
            Err("该 config.key 由 Windows DPAPI 加密，仅在 Windows 上可解密".into())
        }
    }

    /// 识别并解包旧二进制 DPAPI 格式；非该格式返回 None（调用方按更旧格式处理）
    pub fn unwrap_file_bytes(raw: &[u8]) -> Option<Vec<u8>> {
        if !raw.starts_with(MAGIC) {
            return None;
        }
        #[cfg(windows)]
        {
            unprotect(&raw[MAGIC.len()..]).ok()
        }
        #[cfg(not(windows))]
        {
            let _ = raw;
            None
        }
    }

    #[cfg(windows)]
    pub(crate) fn protect(data: &[u8]) -> Result<Vec<u8>, String> {
        use windows::core::PCWSTR;
        use windows::Win32::Foundation::{LocalFree, HLOCAL};
        use windows::Win32::Security::Cryptography::{
            CryptProtectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
        };
        unsafe {
            let input = CRYPT_INTEGER_BLOB {
                cbData: data.len() as u32,
                pbData: data.as_ptr() as *mut u8,
            };
            let entropy = CRYPT_INTEGER_BLOB {
                cbData: ENTROPY.len() as u32,
                pbData: ENTROPY.as_ptr() as *mut u8,
            };
            let mut output = CRYPT_INTEGER_BLOB::default();
            CryptProtectData(
                &input,
                PCWSTR::null(),
                Some(&entropy),
                None,
                None,
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
            .map_err(|e| format!("DPAPI 加密失败: {e}"))?;
            let out = std::slice::from_raw_parts(output.pbData, output.cbData as usize).to_vec();
            let _ = LocalFree(HLOCAL(output.pbData as *mut _));
            Ok(out)
        }
    }

    #[cfg(windows)]
    fn unprotect(data: &[u8]) -> Result<Vec<u8>, String> {
        use windows::Win32::Foundation::{LocalFree, HLOCAL};
        use windows::Win32::Security::Cryptography::{
            CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
        };
        unsafe {
            let input = CRYPT_INTEGER_BLOB {
                cbData: data.len() as u32,
                pbData: data.as_ptr() as *mut u8,
            };
            let entropy = CRYPT_INTEGER_BLOB {
                cbData: ENTROPY.len() as u32,
                pbData: ENTROPY.as_ptr() as *mut u8,
            };
            let mut output = CRYPT_INTEGER_BLOB::default();
            CryptUnprotectData(
                &input,
                None,
                Some(&entropy),
                None,
                None,
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
            .map_err(|e| format!("DPAPI 解密失败(可能已换用户/机器): {e}"))?;
            let out = std::slice::from_raw_parts(output.pbData, output.cbData as usize).to_vec();
            let _ = LocalFree(HLOCAL(output.pbData as *mut _));
            Ok(out)
        }
    }

    #[cfg(windows)]
    fn b64d_std(s: &str) -> Result<Vec<u8>, base64::DecodeError> {
        use base64::Engine as _;
        base64::engine::general_purpose::STANDARD
            .decode(s.trim())
            .map_err(|e| e)
    }
    #[cfg(windows)]
    fn b64e_std(b: &[u8]) -> String {
        use base64::Engine as _;
        base64::engine::general_purpose::STANDARD.encode(b)
    }
}

/// S-02：DPAPI 解密失败（换用户/换机器）时的明确指引文案——指向 .esshbak 便携包
/// （设置 → 备份与同步 → 导出 .esshbak，主密码 Argon2id 信封，已有能力）。
pub fn key_bound_error() -> String {
    #[cfg(windows)]
    {
        "config.key 已绑定原电脑上的 Windows 用户(DPAPI 数据保护)，在当前用户/机器上无法解密已保存的密码。\
恢复方式：回到原电脑原用户，进入 设置 → 备份与同步 → 导出 .esshbak（主密码加密的便携备份），再到本机导入；\
或删除 config.key 重新开始（原有保存的密码将不可恢复）。"
            .to_string()
    }
    #[cfg(not(windows))]
    {
        "config.key 由 Windows DPAPI 加密，当前平台无法解密。请在原 Windows 电脑上导出 .esshbak 便携备份后迁移。"
            .to_string()
    }
}

/// 写 config.key 原子落盘（tmp→rename）；非 Windows 追加 0600 权限（现行为口径）。
fn write_key_file_bytes(p: &Path, data: &[u8]) -> Result<(), String> {
    write_file_atomic(p, data)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(p, fs::Permissions::from_mode(0o600));
    }
    #[cfg(not(unix))]
    {
        let _ = p;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn atomic_write_and_rotate() {
        let dir = std::env::temp_dir().join(format!("easyssh-test-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let p = dir.join("config.json");
        for i in 0..8u32 {
            write_file_atomic(&p, format!("v{i}").as_bytes()).unwrap();
            assert_eq!(fs::read_to_string(&p).unwrap(), format!("v{i}"));
            rotate_backups(&p, "bak", 5);
        }
        assert_eq!(fs::read_to_string(&p).unwrap(), "v7");
        assert_eq!(fs::read_to_string(dir.join("config.json.bak.1")).unwrap(), "v7");
        // 只保留 5 份，bak.6+ 不存在
        assert!(!dir.join("config.json.bak.6").exists());
        assert!(!PathBuf::from(format!("{}.tmp", p.display())).exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn knock_spa_secret_fields_roundtrip() {
        // R-20261122-001:knock.spa.key/hmacKey 加密落盘 → 解密还原(幂等)
        let dek = [7u8; 32];
        let mut sessions = serde_json::json!([
            {
                "host": "h", "port": 22, "username": "u",
                "knock": { "enabled": true, "type": "spa", "spaPort": 62201,
                    "sequence": [], "key": "raw-spa-key", "hmacKey": "raw-hmac-key",
                    "openPorts": "tcp/22", "fwTimeout": 30 }
            }
        ]);
        encrypt_sessions_secrets(&mut sessions, |v| encrypt_secret(v, &dek));
        let enc_key = sessions[0]["knock"]["key"].as_str().unwrap();
        let enc_hmac = sessions[0]["knock"]["hmacKey"].as_str().unwrap();
        assert!(enc_key.starts_with(ENC_PREFIX), "knock.key 未加密: {enc_key}");
        assert!(enc_hmac.starts_with(ENC_PREFIX));
        assert!(!enc_key.contains("raw-spa-key"));
        // 幂等:再加密一次不变
        let enc_key_snapshot = enc_key.to_string();
        encrypt_sessions_secrets(&mut sessions, |v| encrypt_secret(v, &dek));
        assert_eq!(sessions[0]["knock"]["key"].as_str().unwrap(), enc_key_snapshot);
        decrypt_sessions_secrets(&mut sessions, |v| decrypt_secret(v, &dek));
        assert_eq!(sessions[0]["knock"]["key"], "raw-spa-key");
        assert_eq!(sessions[0]["knock"]["hmacKey"], "raw-hmac-key");
    }

    /* ---------- R-20261203-002/S-02：DPAPI 绑定与自动迁移 ---------- */

    fn tmp_store(tag: &str) -> (ConfigStore, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "easyssh-s02-{}-{}-{}",
            tag,
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        ));
        fs::create_dir_all(&dir).unwrap();
        (ConfigStore::new(dir.clone()), dir)
    }

    #[cfg(windows)]
    #[test]
    fn dpapi_text_roundtrip() {
        // 新格式 roundtrip：protect_text_to_bytes → dpapi:<base64> 文本 → unprotect_text 还原
        let key: Vec<u8> = (0..32u8).collect();
        let blob = dpapi::protect_text_to_bytes(&key).expect("protect");
        let text = String::from_utf8(blob.clone()).unwrap();
        assert!(
            text.trim().starts_with(dpapi::DPAPI_TEXT_PREFIX),
            "落盘格式必须是 dpapi: 前缀: {text}"
        );
        assert!(
            !text.contains(key.iter().map(|b| format!("{b:02x}")).collect::<String>().as_str()),
            "dpapi: 密文不得包含裸 key 的十六进制形态"
        );
        let got = dpapi::unprotect_text(&text).expect("unprotect");
        assert_eq!(got, key);
        // 旧二进制 ESSHDPAPI1 格式读兼容（用内部 protect 构造）
        let mut legacy = dpapi::MAGIC.to_vec();
        legacy.extend_from_slice(&dpapi::protect(&key).unwrap());
        assert_eq!(dpapi::unwrap_file_bytes(&legacy).unwrap(), key);
    }

    #[test]
    fn bare_key_auto_migrates_with_rolling_backup() {
        // 旧裸 32B config.key 首次加载：返回同值 + 自动迁移 + 写前滚动备份
        let (store, dir) = tmp_store("migrate");
        let key: Vec<u8> = (9..41u8).collect();
        fs::write(store.key_file(), &key).unwrap();
        let got = store.secret_key().expect("secret_key");
        assert_eq!(&*got, &key);
        if cfg!(windows) {
            // Windows：文件已变为 dpapi: 文本格式；原裸 key 在滚动备份 bak.1
            let raw = fs::read(store.key_file()).unwrap();
            let text = String::from_utf8(raw).unwrap();
            assert!(text.trim().starts_with(dpapi::DPAPI_TEXT_PREFIX), "迁移后应为 dpapi: 文本: {text}");
            let bak = fs::read(dir.join("config.key.bak.1")).unwrap();
            assert_eq!(bak, key, "写前滚动备份必须保留迁移前的裸 key");
            // 再次加载：dpapi: 格式可解，DEK 一致（roundtrip）
            let again = store.secret_key().unwrap();
            assert_eq!(&*again, &key);
        } else {
            // 非 Windows：保持现行为（裸 key 原样落盘，无迁移）
            assert_eq!(fs::read(store.key_file()).unwrap(), key);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn new_key_generated_in_dpapi_text_format() {
        // 新生成 config.key：Windows 上直接 dpapi: 文本格式（绝不落裸 key）
        let (store, dir) = tmp_store("gen");
        let got = store.secret_key().expect("secret_key");
        assert_eq!(got.len(), 32);
        let raw = fs::read(store.key_file()).unwrap();
        if cfg!(windows) {
            let text = String::from_utf8(raw).unwrap();
            assert!(text.trim().starts_with(dpapi::DPAPI_TEXT_PREFIX), "新生成应为 dpapi: 文本: {text}");
            // write_key_file（主密码关闭还原路径）同样 dpapi: 文本格式
            store.write_key_file(&got).unwrap();
            let raw2 = String::from_utf8(fs::read(store.key_file()).unwrap()).unwrap();
            assert!(raw2.trim().starts_with(dpapi::DPAPI_TEXT_PREFIX));
        } else {
            assert_eq!(raw, *got);
        }
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(windows)]
    #[test]
    fn unprotect_failure_reports_portable_backup_hint() {
        // 换用户/换机器模拟：合法 dpapi: 前缀但密文损坏 → 明确错误 + .esshbak 便携包指引
        let (store, dir) = tmp_store("fail");
        let garbage_b64 = {
            use base64::Engine as _;
            base64::engine::general_purpose::STANDARD.encode(b"not-dpapi-ciphertext")
        };
        fs::write(store.key_file(), format!("dpapi:{garbage_b64}")).unwrap();
        let err = store.secret_key().unwrap_err();
        assert!(err.contains("DPAPI"), "应说明 DPAPI 绑定: {err}");
        assert!(err.contains(".esshbak"), "应指向导出便携包: {err}");
        assert!(err.contains("备份与同步"), "应给出 UI 入口: {err}");
        // 拒绝不认识的格式（既非 dpapi: 也非 32B）
        fs::write(store.key_file(), b"junk-data-12345").unwrap();
        let err2 = store.secret_key().unwrap_err();
        assert!(err2.contains("格式无效"), "应拒绝未知格式: {err2}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(not(windows))]
    #[test]
    fn dpapi_prefix_rejected_on_non_windows() {
        // 非 Windows 读到 dpapi: 文件 → 明确报错（不静默、不重新生成）
        let (store, dir) = tmp_store("nonwin");
        fs::write(store.key_file(), "dpapi:AAAA").unwrap();
        let err = store.secret_key().unwrap_err();
        assert!(err.contains(".esshbak") || err.contains("DPAPI"), "应给出指引: {err}");
        let _ = fs::remove_dir_all(&dir);
    }

    /* ================= 方案 §4.1③：schemaVersion + 迁移链 ================= */

    /// ①旧文件无 schemaVersion → 解析为 1 且迁移到 2（含真实字段 user → username）
    #[test]
    fn legacy_config_without_schema_version_parses_as_v1_and_migrates_to_v2() {
        let (store, dir) = tmp_store("schema-legacy");
        let legacy = r#"{"sessions":[{"host":"h","port":22,"user":"ops","password":"pw"}],"settings":{"theme":"dracula"}}"#;
        fs::write(store.config_file(), legacy).unwrap();

        // 缺字段绝不能导致解析失败
        let cfg = store.load().expect("旧配置(无 schemaVersion)必须可解析");
        assert_eq!(cfg.sessions[0]["username"], "ops", "user 字段必须搬进 username");
        assert!(cfg.sessions[0].get("user").is_none(), "旧键 user 必须清除");
        assert_eq!(cfg.settings["theme"], "dracula", "其它字段不得受影响");

        // 纯函数：报告 from=1 → to=2
        let mut root: Value = serde_json::from_str(legacy).unwrap();
        assert_eq!(read_schema_version(&root), 1, "缺字段必须按 1 处理");
        let m = migrate_config_value(&mut root).unwrap();
        assert_eq!((m.from, m.to), (1, 2));
        assert!(m.migrated());
        assert_eq!(root["schemaVersion"], json!(2), "迁移后必须把版本号写回");
        assert!(!m.changes.is_empty(), "必须有真实字段变更记录: {m:?}");

        // 落盘：schemaVersion=2，迁移前旧格式留档 bak.1
        assert_eq!(store.schema_version_on_disk(), Some(2));
        let bak = fs::read_to_string(dir.join("config.json.bak.1")).unwrap();
        assert!(bak.contains("\"user\""), "迁移前的旧格式必须滚动留档: {bak}");
        let _ = fs::remove_dir_all(&dir);
    }

    /// ②已有 v2 文件 → 不重复迁移（幂等：内容逐字节不变、连跑两次无变更）
    #[test]
    fn v2_config_is_not_remigrated() {
        let (store, dir) = tmp_store("schema-v2");
        let v2 = r#"{"schemaVersion":2,"sessions":[{"host":"h","port":22,"username":"ops"}],"settings":{}}"#;
        fs::write(store.config_file(), v2).unwrap();

        let cfg = store.load().expect("v2 配置必须可解析");
        assert_eq!(cfg.sessions[0]["username"], "ops");
        assert_eq!(
            fs::read_to_string(store.config_file()).unwrap(),
            v2,
            "已是 v2 的文件不得被重写"
        );
        assert!(!dir.join("config.json.bak.1").exists(), "v2 不应触发迁移备份");

        // 纯函数幂等：第二次调用无版本变化、无字段变更、内容稳定
        let mut root: Value = serde_json::from_str(v2).unwrap();
        let m1 = migrate_config_value(&mut root).unwrap();
        assert!(!m1.migrated() && m1.changes.is_empty(), "v2 不应再次迁移: {m1:?}");
        let snap = serde_json::to_string(&root).unwrap();
        let m2 = migrate_config_value(&mut root).unwrap();
        assert!(!m2.migrated());
        assert_eq!(serde_json::to_string(&root).unwrap(), snap, "重复迁移不得改变内容");
        let _ = fs::remove_dir_all(&dir);
    }

    /// ③schemaVersion=99 → 显式错误（含实际版本号，且不静默降级改写磁盘）
    #[test]
    fn future_schema_version_is_rejected() {
        let (store, dir) = tmp_store("schema-future");
        let future = r#"{"schemaVersion":99,"sessions":[],"settings":{}}"#;
        fs::write(store.config_file(), future).unwrap();

        let err = store.load().unwrap_err();
        assert!(err.contains("schemaVersion=99"), "错误必须带实际版本号: {err}");
        assert!(err.contains("拒绝"), "必须是显式拒绝: {err}");
        assert_eq!(
            fs::read_to_string(store.config_file()).unwrap(),
            future,
            "拒绝时不得改写/降级磁盘配置"
        );

        // 纯函数同样拒绝（未知中间版本也有明确错误，不静默跳过）
        let mut root: Value = serde_json::from_str(future).unwrap();
        assert!(migrate_config_value(&mut root).is_err());
        let _ = fs::remove_dir_all(&dir);
    }

    /// ⑤迁移后经 save() 序列化 → 回读 schemaVersion=2（且 user 不会复活）
    #[test]
    fn migrated_config_serializes_schema_version_2() {
        let (store, dir) = tmp_store("schema-save");
        fs::write(
            store.config_file(),
            r#"{"sessions":[{"host":"h","port":22,"user":"ops"}],"settings":{}}"#,
        )
        .unwrap();
        let mut cfg = store.load().unwrap();
        store.save(&mut cfg, None).unwrap();

        let root: Value = serde_json::from_str(&fs::read_to_string(store.config_file()).unwrap()).unwrap();
        assert_eq!(root["schemaVersion"], json!(2), "save 必须写当前版本号");
        assert_eq!(root["sessions"][0]["username"], "ops");
        assert!(root["sessions"][0].get("user").is_none(), "迁移后不得再写回旧键");

        // 回读：v2 稳定、幂等
        let again = store.load().unwrap();
        assert_eq!(again.sessions[0]["username"], "ops");
        assert_eq!(store.schema_version_on_disk(), Some(2));
        let _ = fs::remove_dir_all(&dir);
    }

    /* ================= 方案 §3.1③：秘密字段扩面（加密/解密/脱敏同表） ================= */

    /// 按表项路径（`"a"` / `"a.b"`）往会话记录里塞值（测试辅助）
    fn put_secret_path(v: &mut Value, path: &str, val: &str) {
        match path.split_once('.') {
            Some((c, f)) => {
                let o = v.as_object_mut().expect("会话记录必须是对象");
                let child = o.entry(c).or_insert_with(|| json!({}));
                child
                    .as_object_mut()
                    .expect("秘密字段的容器必须是对象")
                    .insert(f.into(), json!(val));
            }
            None => {
                v.as_object_mut()
                    .expect("会话记录必须是对象")
                    .insert(path.into(), json!(val));
            }
        }
    }

    /// 按表项路径取会话记录里的值（测试辅助；缺键返回 None）
    fn secret_path<'a>(v: &'a Value, path: &str) -> Option<&'a Value> {
        match path.split_once('.') {
            Some((c, f)) => v.get(c)?.get(f),
            None => v.get(path),
        }
    }

    /// ①表驱动对称性：`SECRET_FIELDS` 的**会话作用域每一项**都必须被加密（写出后原文不再出现）、
    /// 被解密还原、被脱敏 —— 加密/解密/脱敏走同一张表，扩面一处生效。
    #[test]
    fn every_secret_field_is_encrypted_decrypted_and_masked() {
        let dek = [5u8; 32];
        let session_paths: Vec<&str> = secret_paths(SecretScope::Session).collect();
        assert_eq!(session_paths.len(), 8, "会话作用域应仍是 §3.1③ 的 8 项: {session_paths:?}");
        let mut rec = json!({ "host": "h", "port": 22, "username": "u" });
        for path in &session_paths {
            put_secret_path(&mut rec, path, &format!("plain:{path}"));
        }
        let mut sessions = json!([rec]);

        encrypt_sessions_secrets(&mut sessions, |v| encrypt_secret(v, &dek));
        // ①加密：每个字段都以 enc:v1: 开头，且原串不再出现
        let dumped = serde_json::to_string(&sessions).unwrap();
        for path in &session_paths {
            let path = *path;
            let val = secret_path(&sessions[0], path)
                .and_then(|v| v.as_str())
                .unwrap_or_else(|| panic!("{path} 加密后应仍存在"));
            assert!(val.starts_with(ENC_PREFIX), "{path} 未加密: {val}");
            assert!(
                !dumped.contains(&format!("plain:{path}")),
                "{path} 的原文不得出现在写出的 JSON 里: {dumped}"
            );
        }

        // ②解密：逐字段还原
        decrypt_sessions_secrets(&mut sessions, |v| decrypt_secret(v, &dek));
        for path in &session_paths {
            let path = *path;
            assert_eq!(
                secret_path(&sessions[0], path).and_then(|v| v.as_str()),
                Some(format!("plain:{path}").as_str()),
                "{path} 解密未还原"
            );
        }

        // ③脱敏：逐字段变掩码
        mask_sessions_secrets(&mut sessions);
        for path in &session_paths {
            let path = *path;
            assert_eq!(
                secret_path(&sessions[0], path).and_then(|v| v.as_str()),
                Some(SECRET_MASK),
                "{path} 脱敏未命中（加密与脱敏不是同一张表？）"
            );
        }
    }

    /// ②扩面后的新字段走**真实写入链路**（ConfigStore::save → config.json → load）：
    /// 代理凭据、SPA 密钥、网关凭据（含 fallbacks）落盘后原文一律不再出现，回读可还原。
    #[test]
    fn expanded_secret_fields_have_no_plaintext_on_disk() {
        let (store, dir) = tmp_store("secrets-expand");
        let mut cfg = Config {
            sessions: json!([{
                "name": "生产机", "host": "10.0.0.5", "port": 22, "username": "ops",
                "password": "top-pw", "passphrase": "top-pp",
                "proxy": { "kind": "socks5", "host": "corp", "port": 1080, "username": "pu",
                           "password": "proxy-pw" },
                "knock": { "enabled": true, "type": "spa", "spaPort": 62201,
                           "sequence": [], "openPorts": "tcp/22", "fwTimeout": 30,
                           "key": "spa-key", "hmacKey": "spa-hmac" },
                "gateway": { "hostname": "gw.example.com", "port": 443, "auth": "token",
                             "password": "gw-pw", "token": "gw-token", "otp": "gw-otp",
                             "resourceId": "r1",
                             "fallbacks": [{ "hostname": "gw2", "resourceId": "r2",
                                             "password": "fb-pw", "token": "fb-token",
                                             "otp": "fb-otp" }] }
            }]),
            settings: json!({}),
        };
        store.save(&mut cfg, None).expect("save");
        let disk = fs::read_to_string(store.config_file()).expect("读回 config.json");
        let plains = [
            "top-pw", "top-pp", "proxy-pw", "spa-key", "spa-hmac",
            "gw-pw", "gw-token", "gw-otp", "fb-pw", "fb-token", "fb-otp",
        ];
        for p in plains {
            assert!(!disk.contains(p), "秘密字段 {p} 的明文出现在 config.json: {disk}");
        }
        // 11 个槽位全部写成密文（8 表项中 gateway 的 3 项在主/备上各一次 → 5+3+3）
        assert_eq!(
            disk.matches(ENC_PREFIX).count(),
            11,
            "密文字段个数不符（应有 11 个槽位加密）: {disk}"
        );

        // 回读解密：写链路与读链路一致
        let back = store.load().expect("load");
        let s = &back.sessions[0];
        assert_eq!(s["password"], "top-pw");
        assert_eq!(s["passphrase"], "top-pp");
        assert_eq!(s["proxy"]["password"], "proxy-pw", "代理凭据必须可解密还原");
        assert_eq!(s["knock"]["key"], "spa-key");
        assert_eq!(s["knock"]["hmacKey"], "spa-hmac");
        assert_eq!(s["gateway"]["password"], "gw-pw");
        assert_eq!(s["gateway"]["token"], "gw-token");
        assert_eq!(s["gateway"]["otp"], "gw-otp");
        assert_eq!(s["gateway"]["fallbacks"][0]["password"], "fb-pw", "备用网关同口径");
        assert_eq!(s["gateway"]["fallbacks"][0]["token"], "fb-token");
        assert_eq!(s["gateway"]["fallbacks"][0]["otp"], "fb-otp");
        let _ = fs::remove_dir_all(&dir);
    }

    /// ③防误伤：非秘密字段一律不得被加密、也不得被脱敏；缺失的秘密键不得被凭空创建。
    #[test]
    fn non_secret_fields_are_never_encrypted_or_masked() {
        let dek = [11u8; 32];
        let mut sessions = json!([{
            "name": "生产机", "host": "10.0.0.5", "port": 22, "username": "ops",
            "group": "默认", "authtype": "key",
            "privateKey": "C:/keys/id_rsa",          // 私钥**路径**，非秘密（ssh.rs:298-300）
            "passphrase_typo": "not-a-secret-field",
            "preConnectCommand": "echo hi",
            "expectedFingerprint": "SHA256:abcdef",
            "knock": { "enabled": true, "type": "spa", "openPorts": "tcp/22", "sequence": [1, 2] },
            "proxy": { "kind": "socks5", "host": "corp", "port": 1080, "username": "pu" },
            "gateway": { "hostname": "gw", "port": 443, "username": "gu", "resourceId": "r1" }
        }]);
        let snapshot = sessions.clone();

        encrypt_sessions_secrets(&mut sessions, |v| encrypt_secret(v, &dek));
        assert_eq!(sessions, snapshot, "非秘密字段被加密了（误伤）: {sessions}");

        mask_sessions_secrets(&mut sessions);
        assert_eq!(sessions, snapshot, "非秘密字段被脱敏了（误伤）: {sessions}");
        // 记录里本就没有秘密键 → 脱敏不得凭空创建（否则 UI 会显示"已存密码"）
        assert!(sessions[0]["proxy"].get("password").is_none(), "脱敏不得创建 proxy.password");
        assert!(sessions[0]["gateway"].get("token").is_none(), "脱敏不得创建 gateway.token");
    }

    /// ④向后兼容：旧 config.json（**明文** proxy.password、无 schemaVersion、无 gateway/knock）
    /// 必须照旧可解析（读侧不丢字段、不报错），并在下一次 save 时被加密——
    /// 老配置零手工动作即完成"扩面前明文秘密字段"的收口。
    #[test]
    fn legacy_plaintext_proxy_password_is_encrypted_on_next_save() {
        let (store, dir) = tmp_store("secrets-legacy-plain");
        let legacy = r#"{"sessions":[{"host":"h","port":22,"user":"ops","proxy":{"kind":"socks5","host":"corp","port":1080,"password":"legacy-proxy-pw"}}],"settings":{}}"#;
        fs::write(store.config_file(), legacy).unwrap();

        let mut cfg = store.load().expect("旧配置(含明文代理凭据、无 schemaVersion)必须可解析");
        assert_eq!(
            cfg.sessions[0]["proxy"]["password"], "legacy-proxy-pw",
            "明文代理凭据读侧必须保持可用（缺键/明文都不得导致解析失败）"
        );

        store.save(&mut cfg, None).unwrap();
        let disk = fs::read_to_string(store.config_file()).unwrap();
        assert!(!disk.contains("legacy-proxy-pw"), "下次写回必须已加密: {disk}");

        let back = store.load().expect("加密后必须可回读");
        assert_eq!(back.sessions[0]["proxy"]["password"], "legacy-proxy-pw", "回读必须还原");
        assert_eq!(back.sessions[0]["proxy"]["kind"], "socks5", "代理其它字段不得被误伤");
        assert_eq!(back.sessions[0]["username"], "ops", "user→username 迁移不受影响");
        let _ = fs::remove_dir_all(&dir);
    }
}
