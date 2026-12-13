//! 配置状态：3.x 兼容的 config.json / config.key / knownHosts / 主密码生命周期管理。
use std::path::PathBuf;
use std::sync::Mutex;

use serde_json::{json, Value};
use zeroize::Zeroizing;

use easyssh_core::config::{Config, ConfigStore};
use easyssh_core::crypto::{unwrap_dek, wrap_dek};

/// 主密码状态（与 3.x 一致）：已解包 DEK（内存）/ 连续失败计数。
/// R-20261203-002/S-02：内存中的 DEK 用 Zeroizing 持有——替换/drop 时自动清零。
pub struct ConfigState {
    pub store: ConfigStore,
    unwrapped: Mutex<Option<Zeroizing<Vec<u8>>>>,
    fail_count: Mutex<u32>,
}

pub fn default_base_dir() -> PathBuf {
    // 3.x 便携语义：exe 同目录即配置根目录
    std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|p| p.to_path_buf()))
        .unwrap_or_else(|| PathBuf::from("."))
}

impl ConfigState {
    pub fn new(dir: PathBuf) -> Self {
        Self {
            store: ConfigStore::new(dir),
            unwrapped: Mutex::new(None),
            fail_count: Mutex::new(0),
        }
    }

    fn dek(&self) -> Result<Zeroizing<Vec<u8>>, String> {
        let g = self.unwrapped.lock().unwrap_or_else(|e| e.into_inner());
        self.store.get_dek(g.as_ref().map(|z| z.as_slice()))
    }

    /// 替换内存 DEK：旧值 drop（Zeroizing）自动清零
    fn set_dek(&self, v: Option<Zeroizing<Vec<u8>>>) {
        *self.unwrapped.lock().unwrap_or_else(|e| e.into_inner()) = v;
    }

    /// 读取 config.json（解密密码字段后返回给渲染端）。
    /// v4 修复：使用进程内已解包 DEK——启用主密码后 config.key 已被 .bak 包裹，
    /// 必须用内存中的 DEK 解密（与 3.x getDek 行为一致），否则渲染端拿到密文。
    /// 方案 §3.1③b：`easyssh_core` 的 `ConfigStore::load_with_dek` 现在**同时**解密
    /// `sessions[]` 与 `settings`（同一张秘密表 + 同一遍历入口），因此
    /// `settings.webdavCfg.password` / `settings.geoToken` 到这里已是明文；
    /// 读路径只认 `enc:v1:` 前缀，旧配置里的明文原样返回（不会因升级而读不出来）。
    pub fn load_value(&self) -> Result<Value, String> {
        let dek = self.unwrapped.lock().unwrap_or_else(|e| e.into_inner()).clone();
        let cfg = self.store.load_with_dek(dek.as_ref().map(|z| z.as_slice()))?;
        // v5.3/R-20261120-005(②)：网关秘密字段(gateway.password/token/otp)与顶层
        // password 同口径解密（enc:v1: + DEK；DEK 文件走 DPAPI）
        let mut sessions = cfg.sessions;
        if let Some(k) = &dek {
            crate::gateway::decrypt_gateway_secrets(&mut sessions, |v| {
                easyssh_core::crypto::decrypt_secret(v, k)
            });
        }
        Ok(json!({ "sessions": sessions, "settings": cfg.settings }))
    }

    /// 保存 config.json（密码字段自动加密落盘）。
    /// 方案 §3.1③b：`settings` 段已纳入秘密表，`store.save`（`crypt_config_secrets`）
    /// 会在落盘前把 `settings.webdavCfg.password` / `settings.geoToken` 一并加密，
    /// 因此本函数**无需**再对 settings 单独加密（网关凭据那一步仍保留，幂等不双重加密）。
    pub fn save_value(&self, sessions: Value, settings: Value) -> Result<(), String> {
        let dek = self.dek()?;
        let mut sessions = sessions;
        crate::gateway::encrypt_gateway_secrets(&mut sessions, |v| {
            easyssh_core::crypto::encrypt_secret(v, &dek)
        });
        let mut cfg = Config { sessions, settings };
        self.store.save(&mut cfg, Some(&dek))
    }

    /* ---------- v5(M4)/F-M4-07：会话转发规则（session.forwards 字段） ---------- */
    /* 与 proxy/jumpChain 同模式：规则挂在会话记录一级字段 forwards（本地端口/目标主机/
     * 目标端口/类型等），旧数据无此字段 = 无规则，零迁移。会话键与渲染端 forward.js
     * 一致：host:port:username（port 缺省 22）。 */

    fn session_key_of(rec: &Value) -> Option<String> {
        let host = rec.get("host").and_then(|x| x.as_str())?;
        if host.is_empty() {
            return None;
        }
        let port = rec.get("port").and_then(|x| x.as_u64()).unwrap_or(22);
        let user = rec
            .get("username")
            .or_else(|| rec.get("user"))
            .and_then(|x| x.as_str())
            .unwrap_or("");
        Some(format!("{}:{}:{}", host, port, user))
    }

    /// 读取会话的转发规则集（无 forwards 字段 = 空 = 无规则）
    pub fn session_forwards_get(&self, key: &str) -> Vec<Value> {
        let cfg = match self.store.load() {
            Ok(c) => c,
            Err(_) => return Vec::new(),
        };
        cfg.sessions
            .as_array()
            .map(|arr| {
                arr.iter()
                    .filter(|s| Self::session_key_of(s).as_deref() == Some(key))
                    .filter_map(|s| s.get("forwards").and_then(|f| f.as_array()).cloned())
                    .flatten()
                    .collect()
            })
            .unwrap_or_default()
    }

    /// 保存会话的转发规则集（覆盖式；密码类字段不属于转发规则，天然不入库）
    pub fn session_forwards_set(&self, key: &str, forwards: Vec<Value>) -> Result<(), String> {
        let mut cfg = self.store.load()?;
        let arr = cfg.sessions.as_array_mut().ok_or("sessions 非数组")?;
        let mut hit = false;
        for s in arr.iter_mut() {
            if Self::session_key_of(s).as_deref() == Some(key) {
                if let Some(o) = s.as_object_mut() {
                    o.insert("forwards".into(), Value::Array(forwards.clone()));
                }
                hit = true;
            }
        }
        if !hit {
            return Err(format!("会话不存在: {key}"));
        }
        let dek = self.dek()?;
        self.store.save(&mut cfg, Some(&dek))
    }

    /* ---------- 已知主机指纹 ---------- */
    pub fn knownhosts_get(&self, host: String, port: u16) -> Option<String> {
        let cfg = self.store.load().ok()?;
        cfg.settings
            .get("knownHosts")?
            .get(format!("{}:{}", host, port))?
            .as_str()
            .map(|s| s.to_string())
    }

    pub fn knownhosts_record(&self, host: String, port: u16, fp: String) -> Result<(), String> {
        let mut cfg = self.store.load()?;
        let settings = cfg.settings.as_object_mut().ok_or("settings 非对象")?;
        let kh = settings.entry("knownHosts").or_insert_with(|| json!({}));
        kh.as_object_mut()
            .ok_or("knownHosts 非对象")?
            .insert(format!("{}:{}", host, port), json!(fp));
        let dek = self.dek()?;
        self.store.save(&mut cfg, Some(&dek))
    }

    /* ---------- 主密码 ---------- */
    pub fn masterpw_status(&self) -> Value {
        json!({ "enabled": self.store.masterpw_enabled() })
    }

    pub fn masterpw_unlock(&self, pw: &str) -> Result<(), String> {
        if *self.fail_count.lock().unwrap_or_else(|e| e.into_inner()) >= 5 {
            return Err("错误次数过多,已锁定".into());
        }
        let raw = std::fs::read_to_string(self.store.key_enc_file())
            .map_err(|_| "主密码文件不存在".to_string())?;
        match unwrap_dek(raw.trim(), pw) {
            Ok(dek) => {
                // v5(M1)/F-M1-03：Argon2id 默认化收尾——旧 PBKDF2 格式(wrap:v1/v2)首次用主密码
                // 成功解锁后，后台透明重加密为 wrap:v3(Argon2id, m=64MiB,t=3,p=1)；
                // 重加密失败不影响本次解锁（errors 静默忽略，下次解锁再尝试）。
                // v3 格式绝不降级写回旧格式（S-ENC-02）。
                if easyssh_core::crypto::wrap_version(raw.trim()) != Some(3) {
                    if let Ok(wrapped) = easyssh_core::crypto::wrap_dek(&dek, pw) {
                        let _ = easyssh_core::config::write_file_atomic(
                            &self.store.key_enc_file(),
                            wrapped.as_bytes(),
                        );
                        eprintln!(
                            "[masterpw] wrap 格式透明迁移: v{} → v3(Argon2id)",
                            easyssh_core::crypto::wrap_version(raw.trim()).unwrap_or(0)
                        );
                    }
                }
                self.set_dek(Some(dek));
                *self.fail_count.lock().unwrap_or_else(|e| e.into_inner()) = 0;
                Ok(())
            }
            Err(e) => {
                let mut fc = self.fail_count.lock().unwrap_or_else(|e| e.into_inner());
                *fc += 1;
                if *fc >= 5 {
                    return Err("错误次数过多,已锁定".into());
                }
                Err(e)
            }
        }
    }

    pub fn masterpw_enable(&self, pw: &str) -> Result<(), String> {
        if pw.chars().count() < 6 {
            return Err("主密码至少需要 6 位".into());
        }
        if self.store.masterpw_enabled() {
            return Err("已启用".into());
        }
        let dek = self.store.secret_key()?;
        let wrapped = wrap_dek(&dek, pw)?;
        // v4.3.0：密钥包裹文件写入原子化
        easyssh_core::config::write_file_atomic(&self.store.key_enc_file(), wrapped.as_bytes())
            .map_err(|e| format!("写入 config.key.enc 失败: {e}"))?;
        // 原 config.key 改名 .bak（防手滑保留一份）
        let _ = std::fs::rename(self.store.key_file(), self.store.key_bak_file());
        self.set_dek(Some(dek));
        Ok(())
    }

    pub fn masterpw_change(&self, old_pw: &str, new_pw: &str) -> Result<(), String> {
        if new_pw.chars().count() < 6 {
            return Err("新主密码至少需要 6 位".into());
        }
        let raw = std::fs::read_to_string(self.store.key_enc_file())
            .map_err(|_| "主密码文件不存在".to_string())?;
        let dek = unwrap_dek(raw.trim(), old_pw)?;
        let wrapped = wrap_dek(&dek, new_pw)?;
        easyssh_core::config::write_file_atomic(&self.store.key_enc_file(), wrapped.as_bytes())
            .map_err(|e| format!("写入失败: {e}"))?;
        self.set_dek(Some(dek));
        Ok(())
    }

    pub fn masterpw_disable(&self, pw: &str) -> Result<(), String> {
        let raw = std::fs::read_to_string(self.store.key_enc_file())
            .map_err(|_| "主密码文件不存在".to_string())?;
        let dek = unwrap_dek(raw.trim(), pw)?;
        self.store.write_key_file(&dek)?; // v4.3.1：还原的 config.key 同样走 DPAPI 保护
        std::fs::remove_file(self.store.key_enc_file())
            .map_err(|e| format!("删除 config.key.enc 失败: {e}"))?;
        self.set_dek(Some(dek));
        Ok(())
    }

    pub fn masterpw_reset(&self) -> Result<(), String> {
        let _ = std::fs::remove_file(self.store.key_enc_file());
        let _ = std::fs::remove_file(self.store.key_file());
        // 清空已保存会话密码（会话列表保留）
        let mut cfg = self.store.load().unwrap_or_default();
        if let Some(arr) = cfg.sessions.as_array_mut() {
            for s in arr {
                if let Some(o) = s.as_object_mut() {
                    o.insert("password".into(), json!(""));
                    o.insert("passphrase".into(), json!(""));
                }
            }
        }
        self.store
            .save(&mut cfg, Some(&easyssh_core::config::generate_dek()))?;
        self.set_dek(None);
        Ok(())
    }
}
