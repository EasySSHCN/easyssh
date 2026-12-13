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
const SECRET_FIELDS: [&str; 2] = ["password", "passphrase"];
// R-20261122-001 端口敲门 SPA 密钥:与会话密码同级加密落盘,位于会话记录
// knock.{key,hmacKey}(平铺布局),绝不以明文写入 config.json。
const KNOCK_SPA_SECRET_FIELDS: [&str; 2] = ["key", "hmacKey"];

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
        let candidates = std::iter::once(self.config_file())
            .chain((1..=5).map(|i| self.dir.join(format!("config.json.{}.{}", "bak", i))));
        for path in candidates {
            if let Ok(s) = fs::read_to_string(&path) {
                let trimmed = s.trim();
                if !trimmed.is_empty() && serde_json::from_str::<serde_json::Value>(trimmed).is_ok() {
                    raw = Some(s);
                    break;
                }
            }
        }
        let raw = raw.unwrap_or_else(|| "{}".into());
        let mut cfg: Config = serde_json::from_str(&raw).map_err(|e| format!("config.json 解析失败: {e}"))?;
        let effective = match dek {
            Some(k) => Some(Zeroizing::new(k.to_vec())),
            None => match self.get_dek(None) {
                Ok(k) => Some(k),
                Err(_) => None,
            },
        };
        if let Some(dek) = &effective {
            decrypt_sessions_secrets(&mut cfg.sessions, |v| decrypt_secret(v, dek));
        }
        Ok(cfg)
    }

    pub fn save(&self, cfg: &mut Config, unwrapped: Option<&[u8]>) -> Result<(), String> {
        let dek = self.get_dek(unwrapped)?;
        encrypt_sessions_secrets(&mut cfg.sessions, |v| encrypt_secret(v, &dek));
        let data = serde_json::to_string_pretty(&json!({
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

fn decrypt_sessions_secrets(sessions: &mut Value, f: impl Fn(&str) -> Result<String, String>) {
    if let Some(arr) = sessions.as_array_mut() {
        for s in arr {
            for field in SECRET_FIELDS {
                crypt_secret_field(s, field, true, &f);
            }
            // R-20261122-001:knock.{key,hmacKey} 嵌套路径同样加解密
            if let Some(knock) = s.get_mut("knock") {
                for field in KNOCK_SPA_SECRET_FIELDS {
                    crypt_secret_field(knock, field, true, &f);
                }
            }
        }
    }
}

fn encrypt_sessions_secrets(sessions: &mut Value, f: impl Fn(&str) -> Result<String, String>) {
    if let Some(arr) = sessions.as_array_mut() {
        for s in arr {
            for field in SECRET_FIELDS {
                crypt_secret_field(s, field, false, &f);
            }
            if let Some(knock) = s.get_mut("knock") {
                for field in KNOCK_SPA_SECRET_FIELDS {
                    crypt_secret_field(knock, field, false, &f);
                }
            }
        }
    }
}

/// 单字段加/解密(带 ENC_PREFIX 幂等守卫;decrypt=true 解密,false 加密)。
fn crypt_secret_field(
    obj: &mut Value,
    field: &str,
    decrypt: bool,
    f: &impl Fn(&str) -> Result<String, String>,
) {
    if let Some(v) = obj.get(field).and_then(|x| x.as_str()) {
        let starts_enc = v.starts_with(ENC_PREFIX);
        let hit = if decrypt { starts_enc } else { !v.is_empty() && !starts_enc };
        if hit {
            if let Ok(plain) = f(v) {
                obj[field] = json!(plain);
            }
        }
    }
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
}
