//! E5 hilog 封装：所有 NAPI 导出的错误路径统一经此输出，`hdc hilog | grep EasySSH`
//! 可直接定位（ohos target）；host（Windows cargo check/单测）退化为 eprintln!，
//! 错误文本两侧一致（`[EasySSH][E]` 前缀）。
//!
//! ohos-hilog-binding 仅在 `target_env = "ohos"` 下编译（Cargo.toml target-specific
//! dependency），host 构建零依赖面。tag 统一 "EasySSHNapi"（set_global_options
//! 进程级一次设置，0.2.6 API：LogOptions{domain,tag} 非 Option 字段）。
//! 消息带 NAPI 导出名前缀（sftpMkdir/knockFire/...），与 napi Error 返回给
//! ArkTS 的 reason 文本一致——UI toast 与 hilog 可互相对照。

#[cfg(target_env = "ohos")]
mod imp {
    use std::sync::Once;

    static TAG_INIT: Once = Once::new();

    fn ensure_tag() {
        TAG_INIT.call_once(|| {
            ohos_hilog_binding::set_global_options(ohos_hilog_binding::LogOptions {
                domain: 0x0000,
                tag: "EasySSHNapi",
            });
        });
    }

    pub fn error(msg: &str) {
        ensure_tag();
        // hilog 单条上限约 4KiB，超长截断（错误消息一般远小于此）
        let cut_len = msg.len().min(3500);
        let cut = &msg[..cut_len];
        ohos_hilog_binding::hilog_error!(format!("[EasySSH][E] {cut}"));
    }

    pub fn info(msg: &str) {
        ensure_tag();
        ohos_hilog_binding::hilog_info!(format!("[EasySSH][I] {msg}"));
    }
}

#[cfg(not(target_env = "ohos"))]
mod imp {
    pub fn error(msg: &str) {
        eprintln!("[EasySSH][E] {msg}");
    }

    pub fn info(msg: &str) {
        eprintln!("[EasySSH][I] {msg}");
    }
}

pub use imp::{error, info};

/// 统一错误出口：记 hilog + 构造 napi Error（reason 原样传 ArkTS）。
/// ctx 用导出名（sftpMkdir / knockFire / ...），reason 用各模块既有前缀分类
/// （sftp: / KNOCK_* / WEBDAV_* / ESSHBAK / KEYGEN），UI 按 split('|')[0] 分类提示。
pub fn napi_err(ctx: &str, reason: impl AsRef<str>) -> napi_ohos::Error {
    let r = reason.as_ref();
    error(&format!("{ctx}: {r}"));
    napi_ohos::Error::from_reason(r.to_string())
}
