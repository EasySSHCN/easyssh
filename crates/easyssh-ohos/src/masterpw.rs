//! C-02：主密码 DEK 体系（**逻辑在 `easyssh-mobile-core::masterpw`，本文件只做 NAPI 适配**）。
//!
//! 共享化说明（docs/mobile-spec-compliance-audit.md 第 5 组「一套共享 Rust core」）：
//! 原先鸿蒙与安卓各写一份 ~200 行同构实现；现统一由
//! `crates/easyssh-mobile-core/src/masterpw.rs` 提供（纯 Rust、无绑定依赖），
//! 本文件仅负责 `String` 错误 → NAPI Error 的映射与函数导出，安卓侧同样退化为薄包装。
//!
//! 语义（与桌面 Argon2id `wrap:v3` 同源）：主密码包 32B DEK；PIN 用**同一 DEK** 再包一层；
//! 生物识别取设备密钥库保护的 DEK 副本注回；`masterpwLock` 立即清零。

use napi_derive_ohos::napi;

use crate::logx;

fn map_err(ctx: &str, e: String) -> napi_ohos::Error {
    logx::napi_err(ctx, e)
}

/// 主密码首次设置（ArkTS: masterpwInit(pw)）：生成 DEK → 返回 `wrap:v3:...`。
#[napi]
pub fn masterpw_init(password: String) -> napi_ohos::Result<String> {
    easyssh_mobile_core::masterpw::init(&password).map_err(|e| map_err("masterpwInit", e))
}

/// 主密码解锁（ArkTS: masterpwUnlock(wrap, pw)）：口令正确返回 true 并缓存 DEK。
#[napi]
pub fn masterpw_unlock(wrap: String, password: String) -> bool {
    easyssh_mobile_core::masterpw::unlock(&wrap, &password)
}

/// 用已解锁 DEK 以 PIN 包裹（ArkTS: masterpwWrapWith(pin)）→ `wrap:v3:...`。
#[napi]
pub fn masterpw_wrap_with(password: String) -> napi_ohos::Result<String> {
    easyssh_mobile_core::masterpw::wrap_with(&password).map_err(|e| map_err("masterpwWrapWith", e))
}

/// 用 PIN 解 wrap 并缓存 DEK（ArkTS: masterpwUnlockWith(wrap, pin)）。
#[napi]
pub fn masterpw_unlock_with(wrap: String, password: String) -> bool {
    easyssh_mobile_core::masterpw::unlock(&wrap, &password)
}

/// 改主密码（ArkTS: masterpwChange(oldWrap, oldPw, newPw)）→ 新 `wrap:v3:...`。
#[napi]
pub fn masterpw_change(
    old_wrap: String,
    old_password: String,
    new_password: String,
) -> napi_ohos::Result<String> {
    easyssh_mobile_core::masterpw::change(&old_wrap, &old_password, &new_password)
        .map_err(|e| map_err("masterpwChange", e))
}

/// 导入 DEK（base64，ArkTS: masterpwImport(dekB64)）——生物识别/设备密钥库路径。
#[napi]
pub fn masterpw_import(dek_b64: String) -> napi_ohos::Result<bool> {
    easyssh_mobile_core::masterpw::import_dek(&dek_b64)
        .map(|_| true)
        .map_err(|e| map_err("masterpwImport", e))
}

/// 导出 DEK（base64，ArkTS: masterpwExportDek()）——仅已解锁可用。
#[napi]
pub fn masterpw_export_dek() -> napi_ohos::Result<String> {
    easyssh_mobile_core::masterpw::export_dek().map_err(|e| map_err("masterpwExportDek", e))
}

/// 进程内是否已解锁（ArkTS: masterpwIsUnlocked()）。
#[napi]
pub fn masterpw_is_unlocked() -> bool {
    easyssh_mobile_core::masterpw::is_unlocked()
}

/// 锁回并清零（ArkTS: masterpwLock()）。
#[napi]
pub fn masterpw_lock() {
    easyssh_mobile_core::masterpw::lock();
}
