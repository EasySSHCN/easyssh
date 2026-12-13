//! C-02：主密码 DEK 体系（**逻辑在 `easyssh-mobile-core::masterpw`，本文件只做 UniFFI 适配**）。
//!
//! 共享化说明（docs/mobile-spec-compliance-audit.md 第 5 组「一套共享 Rust core」）：
//! 原先鸿蒙与安卓各写一份同构实现；现统一由 `crates/easyssh-mobile-core/src/masterpw.rs`
//! 提供（纯 Rust、无绑定依赖），本文件仅做 `String` → `SshError` 映射与 UniFFI 导出。
//!
//! 语义（与桌面 Argon2id `wrap:v3` 同源）：主密码包 32B DEK；PIN 用**同一 DEK** 再包一层；
//! 生物识别取设备密钥库保护的 DEK 副本注回；`masterpwLock` 立即清零。

use crate::SshError;

fn err(msg: impl Into<String>) -> SshError {
    SshError::Ssh { msg: msg.into() }
}

/// 主密码首次设置：生成 DEK → 返回 `wrap:v3:...`（Kotlin: `masterpwInit(pw)`）。
#[uniffi::export]
pub fn masterpw_init(password: String) -> Result<String, SshError> {
    easyssh_mobile_core::masterpw::init(&password).map_err(err)
}

/// 主密码解锁：口令正确返回 true 并缓存 DEK。
#[uniffi::export]
pub fn masterpw_unlock(wrap: String, password: String) -> Result<bool, SshError> {
    Ok(easyssh_mobile_core::masterpw::unlock(&wrap, &password))
}

/// 用已解锁 DEK 以 PIN 包裹 → `wrap:v3:...`（Kotlin: `masterpwWrapWith(pin)`）。
#[uniffi::export]
pub fn masterpw_wrap_with(password: String) -> Result<String, SshError> {
    easyssh_mobile_core::masterpw::wrap_with(&password).map_err(err)
}

/// 用 PIN 解 wrap 并缓存 DEK（与 `masterpwUnlock` 同一实现，语义区分）。
#[uniffi::export]
pub fn masterpw_unlock_with(wrap: String, password: String) -> Result<bool, SshError> {
    Ok(easyssh_mobile_core::masterpw::unlock(&wrap, &password))
}

/// 改主密码：旧口令解出 DEK → 新口令重包。
#[uniffi::export]
pub fn masterpw_change(
    old_wrap: String,
    old_password: String,
    new_password: String,
) -> Result<String, SshError> {
    easyssh_mobile_core::masterpw::change(&old_wrap, &old_password, &new_password).map_err(err)
}

/// 导入 DEK（base64）——生物识别/设备密钥库路径。
#[uniffi::export]
pub fn masterpw_import(dek_b64: String) -> Result<bool, SshError> {
    easyssh_mobile_core::masterpw::import_dek(&dek_b64).map(|_| true).map_err(err)
}

/// 导出 DEK（base64）——仅已解锁可用（供设备密钥库保存）。
#[uniffi::export]
pub fn masterpw_export_dek(dek_b64_hint: Option<String>) -> Result<String, SshError> {
    // 参数仅为 UniFFI 生成签名稳定（无实际用途）
    let _ = dek_b64_hint;
    easyssh_mobile_core::masterpw::export_dek().map_err(err)
}

/// 进程内是否已解锁。
#[uniffi::export]
pub fn masterpw_is_unlocked() -> bool {
    easyssh_mobile_core::masterpw::is_unlocked()
}

/// 锁回并清零 DEK。
#[uniffi::export]
pub fn masterpw_lock() {
    easyssh_mobile_core::masterpw::lock();
}
