//! 连接选项等共享类型（渲染端 → 后端命令参数）。
use serde::Deserialize;

/// v5(M2)/F-M2-05：会话级前置代理配置（存于会话记录的 `proxy` 字段；
/// 旧数据无此字段时按 None 处理 = 无代理，v4 sessions 完全兼容）。
#[derive(Debug, Clone, Default, serde::Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct ProxyCfg {
    /// none | socks5 | http（空串按 none）
    pub kind: String,
    pub host: String,
    pub port: u16,
    pub username: Option<String>,
    pub password: Option<String>,
}

impl ProxyCfg {
    pub fn enabled(&self) -> bool {
        matches!(self.kind.as_str(), "socks5" | "http") && !self.host.is_empty()
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConnectOpts {
    pub host: String,
    #[serde(default = "default_port")]
    pub port: u16,
    #[serde(alias = "username")]
    pub user: String,
    #[serde(default)]
    pub authtype: String, // password | key（兼容字段：3.x 重连路径不传，按 privateKey 是否提供判定）
    #[serde(default)]
    pub username: Option<String>, // 3.x 字段名（已由 user 的 alias 覆盖，占位避免误报）
    #[serde(default)]
    pub password: String,
    #[serde(default)]
    pub private_key: Option<String>,
    #[serde(default)]
    pub passphrase: Option<String>,
    #[serde(default)]
    pub expected_fingerprint: Option<String>,
    #[serde(default = "default_cols")]
    pub cols: u32,
    #[serde(default = "default_rows")]
    pub rows: u32,
    // R-20261122-001 端口敲门兼容：连接表单收集的 knock 配置与前置命令钩子
    // （旧数据/3.x 重连路径不传 = 不敲门不执行钩子，完全向后兼容）
    #[serde(default)]
    pub knock: Option<crate::knock::KnockCfg>,
    #[serde(default)]
    pub pre_connect_command: String,
    /// v5.4/§3.2①：会话级 SSH 算法模式（strict 白名单 / legacy 兼容老服务器）。
    /// 渲染端字段名 `compatMode`；旧数据/旧渲染端不传 → serde 默认 strict（向后兼容，
    /// 无需迁移 configstate / backup_sync 的会话 schema）。
    #[serde(default, alias = "compat_mode")]
    pub compat_mode: crate::algo_policy::CompatMode,
    /// v5.4/§1.2③ Phase 1：是否先用本机 SSH Agent（Windows OpenSSH 管道）做公钥认证。
    /// 渲染端字段名 `useAgent`；缺省 false（旧配置/旧渲染端完全兼容）。
    /// agent 不可用时 authenticate() 只 warn 一行并降级到原有流程，不会中断连接。
    #[serde(default)]
    pub use_agent: bool,
}

fn default_port() -> u16 {
    22
}
fn default_cols() -> u32 {
    80
}
fn default_rows() -> u32 {
    24
}
