//! UniFFI 绑定生成工具（参考 Jmail core/bindings 模式）。
//!
//! 用法（先编 host cdylib，再生成 Kotlin 到 bindings/android/）：
//! ```text
//! cargo build
//! cargo run --bin uniffi-bindgen -- generate ^
//!   --library target\release\easyssh_android.dll --language kotlin --out-dir bindings\android
//! ```
//! 生成物提交仓库（code review 可见、CI 无需装 NDK 也能编译 Kotlin 层）。
fn main() {
    uniffi::uniffi_bindgen_main()
}
