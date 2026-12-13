//! EasySSH v4 核心库：与 EasySSH 3.x (Electron) 二进制兼容的配置/加密层。
//!
//! 兼容协议（见 3.x main.js）：
//! - 会话密码字段落盘为 `enc:v1:<iv>:<tag>:<密文>`（AES-256-GCM，DEK=config.key 32 字节）
//! - 主密码启用后 DEK 被包裹为 `config.key.enc` = `wrap:v1:<salt>:<iv>:<tag>:<密文>`
//!   （KEK = PBKDF2-HMAC-SHA256(口令, salt, 100000, 32)）
//! - config.json 结构 { sessions: [...], settings: {...} }，sessions 在 3.x 内为
//!   整体加密或明文（见 config.rs 的读取兼容）

pub mod config;
pub mod crypto;
pub mod lockout;
pub mod logging; // 方案 §4.3①：结构化日志 tracing + 按天轮转 + 级别可调 // §3.3④：会话锁定（状态机 + 闲置自动锁策略）
pub mod ota_sign;
pub mod recording;
pub mod sshconfig;
pub mod trzsz; // 方案 §1.1③ 第一步：trzsz 协议帧识别与拦截（纯识别层，无 UI/无网络；设计稿 docs/design/trzsz-zmodem-design.md）
