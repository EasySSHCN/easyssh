//! 主密码 DEK 体系（双端共享）：与桌面 Argon2id `wrap:v3` 同源，PIN 派生同一 DEK。
//!
//! 背景（docs/mobile-spec-compliance-audit.md C-02）：方案 §2/§7-E3 要求「启动锁底层即
//! Windows 主密码体系（同一口令派生）」；旧实现是独立 6 位 PIN + SHA-256 摘要。
//!
//! 模型（与 `easyssh-core::crypto` 同一套原语，双端逐字节同格式）：
//! - 根 = 32B 随机 DEK（与桌面 `config.key` 同语义）；
//! - 主密码 → `wrap_dek(dek, password)` = `wrap:v3:<salt>:<iv>:<tag>:<ct>`
//!   （Argon2id m=64MiB,t=3,p=1，桌面主密码 / `.esshbak` 信封同参数）；
//! - PIN → **同一 DEK** 再包一层（`lock.pin.wrap`），故 PIN 与主密码派生同一根密钥；
//! - 生物识别 → 由设备密钥库（Android Keystore / HarmonyOS HUKS-Asset）保护的 DEK 副本
//!   （`masterpw.dek`，base64）经 [`import_dek`] 注回进程；
//! - 进程内缓存只在解锁后存在，[`lock`] 立即清零。
//!
//! 错误统一 `String`，绑定层按前缀给用户提示：`MASTERPW_ARG` / `MASTERPW_WRAP` /
//! `MASTERPW_OLD` / `MASTERPW_DEK` / `MASTERPW_LOCKED`。

use std::sync::Mutex;

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine as _;
use easyssh_core::crypto::{unwrap_dek, wrap_dek};

/// 进程内 DEK 缓存（`Mutex::new(None)` 为 const，可作 static 初值）
static DEK: Mutex<Option<Vec<u8>>> = Mutex::new(None);

/// 主密码最小长度（方案要求「同一口令派生」，弱口令直接拒绝）
pub const MIN_PASSWORD_LEN: usize = 8;

fn cache(dek: Vec<u8>) {
    if let Ok(mut g) = DEK.lock() {
        *g = Some(dek);
    }
}

fn random_dek() -> Vec<u8> {
    use rand::RngCore;
    let mut dek = vec![0u8; 32];
    rand::thread_rng().fill_bytes(&mut dek);
    dek
}

/// 用当前已解锁 DEK 执行 `f`（未解锁返回 `MASTERPW_LOCKED`）。
pub fn with_dek<T>(f: impl FnOnce(&[u8]) -> Result<T, String>) -> Result<T, String> {
    let g = DEK
        .lock()
        .map_err(|_| "MASTERPW_LOCKED: 密钥缓存不可用".to_string())?;
    let dek = g
        .as_ref()
        .ok_or_else(|| "MASTERPW_LOCKED: 主密码尚未解锁".to_string())?;
    f(dek.as_slice())
}

/// 首次设置主密码：生成 32B DEK → 返回 `wrap:v3:...`（调用方存 preferences），DEK 进缓存。
pub fn init(password: &str) -> Result<String, String> {
    if password.chars().count() < MIN_PASSWORD_LEN {
        return Err(format!("MASTERPW_ARG: 主密码至少 {MIN_PASSWORD_LEN} 位"));
    }
    let dek = random_dek();
    let wrapped = wrap_dek(&dek, password).map_err(|e| format!("MASTERPW_WRAP: {e}"))?;
    cache(dek);
    Ok(wrapped)
}

/// 用主密码解 `wrap`：口令正确返回 true 并缓存 DEK；口令错返回 false（不抛错，供 UI 计次）。
pub fn unlock(wrap: &str, password: &str) -> bool {
    match unwrap_dek(wrap, password) {
        Ok(dek) => {
            cache(dek.to_vec());
            true
        }
        Err(_) => false,
    }
}

/// 用已解锁 DEK 以另一口令（PIN）包裹 → `wrap:v3:...`（调用方存 securestore `lock.pin.wrap`）。
pub fn wrap_with(password: &str) -> Result<String, String> {
    if password.is_empty() {
        return Err("MASTERPW_ARG: 口令不能为空".to_string());
    }
    with_dek(|dek| wrap_dek(dek, password).map_err(|e| format!("MASTERPW_WRAP: {e}")))
}

/// 改主密码：旧口令解出 DEK → 新口令重包（返回新 wrap，DEK 保持缓存）。
pub fn change(old_wrap: &str, old_password: &str, new_password: &str) -> Result<String, String> {
    if new_password.chars().count() < MIN_PASSWORD_LEN {
        return Err(format!("MASTERPW_ARG: 新密码至少 {MIN_PASSWORD_LEN} 位"));
    }
    let dek = unwrap_dek(old_wrap, old_password).map_err(|_| "MASTERPW_OLD: 旧主密码不正确")?;
    let wrapped = wrap_dek(&dek, new_password).map_err(|e| format!("MASTERPW_WRAP: {e}"))?;
    cache(dek.to_vec());
    Ok(wrapped)
}

/// 导入 DEK（base64）——生物识别/设备密钥库路径。
pub fn import_dek(dek_b64: &str) -> Result<(), String> {
    let dek = B64
        .decode(dek_b64.trim())
        .map_err(|e| format!("MASTERPW_DEK: {e}"))?;
    if dek.len() != 32 {
        return Err(format!(
            "MASTERPW_DEK: DEK 长度异常（期望 32B，实际 {}B）",
            dek.len()
        ));
    }
    cache(dek);
    Ok(())
}

/// 导出 DEK（base64）——仅已解锁可用（供设备密钥库保存）。
pub fn export_dek() -> Result<String, String> {
    with_dek(|dek| Ok(B64.encode(dek)))
}

/// 进程内是否已解锁。
pub fn is_unlocked() -> bool {
    DEK.lock().map(|g| g.is_some()).unwrap_or(false)
}

/// 锁回并清零 DEK。
pub fn lock() {
    if let Ok(mut g) = DEK.lock() {
        if let Some(mut dek) = g.take() {
            dek.iter_mut().for_each(|b| *b = 0);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_master_and_pin() {
        lock();
        let wrap = init("master-password-1").expect("init");
        assert!(wrap.starts_with("wrap:v3:"));
        assert!(is_unlocked());
        // PIN 由同一 DEK 派生
        let pin_wrap = wrap_with("123456").expect("pin wrap");
        lock();
        assert!(!is_unlocked());
        assert!(unlock(&pin_wrap, "123456"), "PIN 应解出同一 DEK");
        assert!(!unlock(&pin_wrap, "000000"), "错误 PIN 必须失败");
        lock();
        assert!(unlock(&wrap, "master-password-1"), "主密码应可解");
        assert!(!unlock(&wrap, "wrong-password"), "错误主密码必须失败");
        lock();
    }

    #[test]
    fn short_password_rejected() {
        assert!(init("1234567").is_err());
        let wrap = init("12345678").expect("8 位应通过");
        assert!(change(&wrap, "12345678", "short").is_err());
        let new_wrap = change(&wrap, "12345678", "new-password-9").expect("改密应成功");
        assert!(unlock(&new_wrap, "new-password-9"));
        lock();
    }
}
