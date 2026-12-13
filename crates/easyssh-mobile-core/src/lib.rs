//! # easyssh-mobile-core
//!
//! EasySSH 手机端**共享数据面**（docs/mobile-ui-design.md §8「共享层（Rust）」的落地补齐）。
//!
//! 现状问题（docs/mobile-spec-compliance-audit.md）：`easyssh-core` 只共享了信封加密/OTA 签名，
//! 而 SSH/SFTP/PPK/knock/tunnel 在 `crates/easyssh-ohos` 与 `crates/easyssh-android` 各写一份
//! （46KB ssh.rs + 40KB ppk.rs + 14KB knock.rs + 18KB tunnel.rs 平行复制）。
//!
//! 本 crate 收敛**与绑定层无关**的那部分逻辑（可被 NAPI 与 UniFFI 同时复用）：
//! - [`sftp_xfer`]：SFTP 流式下载/上传（`.part` 断点续传、进度、取消、8GiB 防御上限）；
//! - [`masterpw`]：主密码 DEK 体系（Argon2id `wrap:v3` 同源 + PIN 派生同一 DEK）。
//!
//! 错误统一为 `String`（双端绑定层各自 map 成 NAPI Error / UniFFI SshError），
//! 因此本 crate 不依赖 napi-ohos / uniffi，可交叉编译到任意目标。
//!
//! 后续（未在本轮迁移，已在合规报告登记）：`ppk`（OpenSSH/PPK v2v3 解析）、`knock`
//! （fwknop SPA + knockd 序列）、`tunnel`（网关 WSS loopback 泵）——三者依赖各自的
//! session/handle 类型与 FFI 上下文，抽取需连同 `SshSession` 抽象一起做，风险与回归面更大。

pub mod masterpw;
pub mod sftp_xfer;
