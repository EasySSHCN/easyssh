//! `~/.ssh/config` 导入（方案 §1.4②）：纯解析库，不做 UI、不读真实配置、不碰网络。
//!
//! ## 与 `config.rs` 的对齐说明
//!
//! `config.rs` 的会话列表是 `serde_json::Value`（为了二进制兼容 3.x 的 config.json，
//! 没有类型化的 `Host` / `Server` 结构），**无法直接复用**；因此本模块自持一个扁平
//! 结果结构 [`SshConfigHost`]，字段与主机编辑所需（别名 / 地址 / 端口 / 用户名 /
//! 私钥 / 跳板 / 代理命令）一一对应，**由调用方负责转换成 session 记录**
//! （典型转换：`hostname` 为空时回落到 `alias`、`port` 为空时取 22、
//! 私钥路径原样落 `identity_file`）。
//!
//! ## 遵循的 OpenSSH 行为
//!
//! - 关键字**大小写不敏感**（`HostName` / `hostname` / `hOsTnAmE` 等价）；
//! - 同时接受 `Key value` 与 `Key=value`（以及 `Key = value`）两种写法；
//! - `#` 注释（整行或行内，未加引号且位于词首）与空行忽略；
//! - 值可用单/双引号包裹，**引号内的空格原样保留**（Windows 私钥路径常见）；
//! - `Host a b c` 一行声明多个别名 → **每个别名各产出一条记录**（同段共享其余字段）；
//! - 通配段（别名含 `*` / `?`，或以 `!` 取反）**不是真实主机**：仍解析出来，但
//!   `is_pattern = true`，调用方必须 `filter(|h| !h.is_pattern)` 之后才可当主机导入
//!   （`Host *` 段常被用作全局默认值，保留它便于后续做缺省填充）；
//! - 首个 `Host` 之前的孤立关键字按 OpenSSH 的"全局默认"语义收集为 `alias = "*"`、
//!   `is_pattern = true` 的一条记录（永远不会被当成主机）；
//! - 未知关键字（`ServerAliveInterval` / `Include` / `Match` 等）静默忽略；
//! - 多个同名关键字取值时，**只保留第一个**（与 OpenSSH 对 `HostName`/`Port`/`User`
//!   等单值关键字的"首次生效"一致）。
//!
//! ## 分层
//!
//! - [`parse_ssh_config`]：唯一解析本体，只吃 `&str`，无 IO，便于测试；
//! - [`parse_ssh_config_file`]：文件 IO 薄封装（读文本后转调上面的函数）。

use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

/// 从 ssh config 解析出的一条主机记录。
///
/// 注意：本结构由 [`super::config`] 之外的调用方转换为 `config.json` 的 session，
/// 字段本身**只承载文件里写了什么**，不补默认值（不把 `port` 填成 22、不把
/// `hostname` 填成 `alias`），避免"用户没写却被当成写了"。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SshConfigHost {
    /// 别名（`Host` 后的某一列）。通配段时为字面模式串，例如 `*`、`*.example.com`。
    pub alias: String,
    /// 目标地址（`HostName`），未写为 `None`。
    pub hostname: Option<String>,
    /// 登录用户（`User`），未写为 `None`。
    pub user: Option<String>,
    /// 端口（`Port`），未写或非法数字为 `None`。
    pub port: Option<u16>,
    /// 私钥路径（`IdentityFile`），引号已剥离、内部空格保留。
    pub identity_file: Option<String>,
    /// 跳板（`ProxyJump`），原样保留（可能含 `user@host:port` 或逗号链）。
    pub proxy_jump: Option<String>,
    /// 代理命令（`ProxyCommand`），原样保留（含 `%h:%p` 变量）。
    pub proxy_command: Option<String>,
    /// `true` 表示该条目来自通配段（`*` / `?` / `!`），**不是可导入的真实主机**。
    pub is_pattern: bool,
}

/// 解析 `~/.ssh/config` 文本。
///
/// 纯函数：不读文件、不 panic（任何残缺输入都只会得到更少的记录或字段为 `None`）。
pub fn parse_ssh_config(text: &str) -> Vec<SshConfigHost> {
    // Windows 侧文件常带 BOM，先剥掉，避免首行 `Host` 变成 `\u{feff}Host`。
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);

    let mut out: Vec<SshConfigHost> = Vec::new();
    let mut current: Option<Block> = None;
    // 首个 `Host` 之前的全局默认（OpenSSH 语义：对所有主机生效）。
    let mut global = Block::default();
    let mut global_started = false;

    for raw in text.lines() {
        let tokens = tokenize_line(raw);
        if tokens.is_empty() {
            continue;
        }
        let (key, args) = split_key_args(&tokens);
        let keyword = key.to_ascii_lowercase();

        if keyword == "host" {
            // 收口上一段；若是第一次遇到 Host，先把全局默认落成 pattern 记录。
            if let Some(block) = current.take() {
                push_block(&mut out, block);
            }
            if !global_started {
                global_started = true;
                if global.has_fields() {
                    push_block(&mut out, std::mem::take(&mut global));
                }
            }
            current = Some(Block {
                aliases: args
                    .into_iter()
                    .map(|a| a.trim().to_string())
                    .filter(|a| !a.is_empty())
                    .collect(),
                ..Block::default()
            });
            continue;
        }

        // 关键字行：有 Host 段就归入该段，否则归入全局默认（可能是 `Host *` 之前的默认值）。
        let target = match current.as_mut() {
            Some(block) => block,
            None => &mut global,
        };
        target.set(&keyword, args.join(" ").trim().to_string());
    }

    if let Some(block) = current.take() {
        push_block(&mut out, block);
    }
    out
}

/// 读取并解析指定路径的 ssh config 文件（`README`/`~/.ssh/config` 都可用）。
///
/// 只是 [`parse_ssh_config`] 的 IO 薄封装；文件不存在等错误由 `std::io::Error` 透出，
/// 调用方自行决定"没有配置就跳过"还是提示用户。
/// 导入用入口：解析文本并**剔除通配段**（`Host *` / `!x` 等 `is_pattern=true`）。
///
/// 产品导入链路（`import_ssh_config` / `import_ssh_config_text` 命令）必须走本函数，
/// 不得自行实现过滤——否则"通配段被当真实主机导入"的缺陷会复现。
pub fn parse_importable_hosts(text: &str) -> Vec<SshConfigHost> {
    parse_ssh_config(text).into_iter().filter(|h| !h.is_pattern).collect()
}

/// 导入用入口（文件版）：读文件后走 [`parse_importable_hosts`]。
pub fn parse_importable_hosts_file(path: &Path) -> std::io::Result<Vec<SshConfigHost>> {
    let text = std::fs::read_to_string(path)?;
    Ok(parse_importable_hosts(&text))
}

pub fn parse_ssh_config_file(path: &Path) -> std::io::Result<Vec<SshConfigHost>> {
    let text = fs::read_to_string(path)?;
    Ok(parse_ssh_config(&text))
}

/// 一个 `Host` 段（或全局默认段）的中间态。
#[derive(Debug, Clone, Default)]
struct Block {
    aliases: Vec<String>,
    hostname: Option<String>,
    user: Option<String>,
    port: Option<u16>,
    identity_file: Option<String>,
    proxy_jump: Option<String>,
    proxy_command: Option<String>,
}

impl Block {
    fn has_fields(&self) -> bool {
        !self.aliases.is_empty()
            || self.hostname.is_some()
            || self.user.is_some()
            || self.port.is_some()
            || self.identity_file.is_some()
            || self.proxy_jump.is_some()
            || self.proxy_command.is_some()
    }

    /// 写入一个关键字；单值关键字只认首次出现（OpenSSH 行为）。
    fn set(&mut self, keyword: &str, value: String) {
        if value.is_empty() {
            return;
        }
        match keyword {
            "hostname" => set_once(&mut self.hostname, value),
            "user" => set_once(&mut self.user, value),
            "port" => {
                if self.port.is_none() {
                    // 非法端口不 panic：留 None，由调用方回落到默认 22。
                    self.port = value.parse::<u16>().ok();
                }
            }
            "identityfile" => set_once(&mut self.identity_file, value),
            "proxyjump" => set_once(&mut self.proxy_jump, value),
            "proxycommand" => set_once(&mut self.proxy_command, value),
            // 其余关键字（ServerAliveInterval / Include / Match / IdentityAgent …）忽略。
            _ => {}
        }
    }
}

fn set_once(slot: &mut Option<String>, value: String) {
    if slot.is_none() {
        *slot = Some(value);
    }
}

/// 把一个段展开为若干条记录：每个别名一条；无别名的全局段记为 `*` 且标记 pattern。
fn push_block(out: &mut Vec<SshConfigHost>, block: Block) {
    let pattern_of = |alias: &str| {
        alias.starts_with('!') || alias.contains('*') || alias.contains('?')
    };

    let make = |alias: &str, is_pattern: bool| SshConfigHost {
        alias: alias.to_string(),
        hostname: block.hostname.clone(),
        user: block.user.clone(),
        port: block.port,
        identity_file: block.identity_file.clone(),
        proxy_jump: block.proxy_jump.clone(),
        proxy_command: block.proxy_command.clone(),
        is_pattern,
    };

    if block.aliases.is_empty() {
        // 全局默认段（首个 Host 之前的关键字）：不是主机，标记为 pattern。
        if block.has_fields() {
            out.push(make("*", true));
        }
        return;
    }
    for alias in &block.aliases {
        let is_pattern = pattern_of(alias);
        out.push(make(alias, is_pattern));
    }
}

/// 按空白切词，但尊重单/双引号；未加引号且处于词首的 `#` 视为行内注释起点。
fn tokenize_line(line: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut cur = String::new();
    let mut in_token = false;
    let mut quote: Option<char> = None;

    for ch in line.chars() {
        match quote {
            Some(q) => {
                if ch == q {
                    quote = None;
                } else {
                    cur.push(ch);
                }
            }
            None => {
                if ch == '"' || ch == '\'' {
                    quote = Some(ch);
                    in_token = true;
                } else if ch.is_whitespace() {
                    if in_token {
                        out.push(std::mem::take(&mut cur));
                        in_token = false;
                    }
                } else if ch == '#' && !in_token {
                    break; // 行内注释：只认位于词首的未加引号 `#`
                } else {
                    cur.push(ch);
                    in_token = true;
                }
            }
        }
    }
    if in_token {
        // 引号未闭合也照样落一个词，绝不 panic。
        out.push(cur);
    }
    out
}

/// 把一个逻辑行拆成「关键字 + 参数列表」，兼容 `Key value` / `Key=value` / `Key = value`。
fn split_key_args(tokens: &[String]) -> (String, Vec<String>) {
    let mut key = tokens[0].clone();
    let mut args: Vec<String> = Vec::new();

    // 形如 `HostName=10.0.0.1`（等号粘在关键字上）。
    if let Some(pos) = key.find('=') {
        if pos > 0 {
            let tail = key[pos + 1..].to_string();
            key.truncate(pos);
            if !tail.is_empty() {
                args.push(tail);
            }
        }
    }
    args.extend(tokens.iter().skip(1).cloned());

    // 形如 `HostName = 10.0.0.1` 或 `HostName =10.0.0.1`。
    if let Some(first) = args.first().cloned() {
        if first == "=" {
            args.remove(0);
        } else if let Some(stripped) = first.strip_prefix('=') {
            if stripped.is_empty() {
                args.remove(0);
            } else if let Some(slot) = args.first_mut() {
                *slot = stripped.to_string();
            }
        }
    }

    (key, args)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// ① 基本段：HostName / User / Port。
    #[test]
    fn parses_basic_host_block() {
        let cfg = "\
Host web1
    HostName 192.0.2.10
    User deploy
    Port 2200
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 1);
        let h = &hosts[0];
        assert_eq!(h.alias, "web1");
        assert_eq!(h.hostname.as_deref(), Some("192.0.2.10"));
        assert_eq!(h.user.as_deref(), Some("deploy"));
        assert_eq!(h.port, Some(2200));
        assert!(!h.is_pattern);
        assert!(h.identity_file.is_none());
        assert!(h.proxy_jump.is_none());
        assert!(h.proxy_command.is_none());
    }

    /// ② `Host *` 通配段被标为 pattern，不会被当成真实主机。
    #[test]
    fn wildcard_block_is_flagged_as_pattern() {
        let cfg = "\
Host *
    User admin
    ServerAliveInterval 30

Host web1
    HostName 192.0.2.11
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 2, "两个段应各出一条：{hosts:?}");

        let stars: Vec<&SshConfigHost> = hosts.iter().filter(|h| h.is_pattern).collect();
        assert_eq!(stars.len(), 1);
        assert_eq!(stars[0].alias, "*");
        assert_eq!(stars[0].user.as_deref(), Some("admin"));

        let real: Vec<&SshConfigHost> = hosts.iter().filter(|h| !h.is_pattern).collect();
        assert_eq!(real.len(), 1, "过滤 pattern 后应只剩真实主机");
        assert_eq!(real[0].alias, "web1");
    }

    /// ③ 注释与空行被忽略（整行、缩进、行内三种）。
    #[test]
    fn skips_comments_and_blank_lines() {
        let cfg = "\
# 顶部注释

Host web1   # 行内注释
    # 缩进注释
    HostName 192.0.2.12

    User ops
\t
   
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 1, "注释/空行不应产生记录：{hosts:?}");
        let h = &hosts[0];
        assert_eq!(h.alias, "web1");
        assert_eq!(h.hostname.as_deref(), Some("192.0.2.12"));
        assert_eq!(h.user.as_deref(), Some("ops"));
    }

    /// ④ 引号包裹的路径保留内部空格（双引号 / 单引号两种）。
    #[test]
    fn keeps_spaces_in_quoted_paths() {
        let cfg = "\
Host win
    IdentityFile \"C:\\Users\\me\\.ssh\\my key\"
    User bob

Host unix
    IdentityFile '/home/u/.ssh/my key2'
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 2);
        assert_eq!(
            hosts[0].identity_file.as_deref(),
            Some(r"C:\Users\me\.ssh\my key"),
            "双引号内的空格必须保留"
        );
        assert_eq!(
            hosts[1].identity_file.as_deref(),
            Some("/home/u/.ssh/my key2"),
            "单引号内的空格必须保留"
        );
    }

    /// ⑤ ProxyJump 与 ProxyCommand（含 `%h:%p` 变量与多词取值）。
    #[test]
    fn parses_proxy_jump_and_proxy_command() {
        let cfg = "\
Host inner
    HostName 10.0.0.5
    ProxyJump bastion

Host hidden
    ProxyCommand ssh -W %h:%p bastion
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 2);
        assert_eq!(hosts[0].proxy_jump.as_deref(), Some("bastion"));
        assert!(hosts[0].proxy_command.is_none());
        assert_eq!(
            hosts[1].proxy_command.as_deref(),
            Some("ssh -W %h:%p bastion"),
            "ProxyCommand 的多词取值要整串保留"
        );
        assert!(hosts[1].proxy_jump.is_none());
    }

    /// ⑥ `Key=Value` 写法（含 `Key = Value` 变体）。
    #[test]
    fn parses_key_equals_value_form() {
        let cfg = "\
Host eq
HostName=10.1.1.1
User=root
Port=2222
IdentityFile=/root/.ssh/id_rsa

Host eq2
HostName = 10.1.1.2
Port = 2200
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 2, "{hosts:?}");

        let h = &hosts[0];
        assert_eq!(h.alias, "eq");
        assert_eq!(h.hostname.as_deref(), Some("10.1.1.1"));
        assert_eq!(h.user.as_deref(), Some("root"));
        assert_eq!(h.port, Some(2222));
        assert_eq!(h.identity_file.as_deref(), Some("/root/.ssh/id_rsa"));

        let h2 = &hosts[1];
        assert_eq!(h2.hostname.as_deref(), Some("10.1.1.2"));
        assert_eq!(h2.port, Some(2200));
    }

    /// ⑦ 多别名 `Host a b c`：每个别名一条，共享其余字段。
    #[test]
    fn expands_multiple_aliases() {
        let cfg = "\
Host a b c
    HostName 10.2.0.1
    User u
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 3, "{hosts:?}");
        let aliases: Vec<&str> = hosts.iter().map(|h| h.alias.as_str()).collect();
        assert_eq!(aliases, vec!["a", "b", "c"]);
        assert!(hosts.iter().all(|h| !h.is_pattern));
        assert!(hosts.iter().all(|h| h.hostname.as_deref() == Some("10.2.0.1")));
        assert!(hosts.iter().all(|h| h.user.as_deref() == Some("u")));
    }

    /// ⑧ 残缺输入不 panic：只有 Host、只有 Host 关键字、垃圾行、非法端口。
    #[test]
    fn malformed_input_never_panics() {
        // 只有 Host 没有其它字段
        let hosts = parse_ssh_config("Host lonely\n");
        assert_eq!(hosts.len(), 1);
        assert_eq!(hosts[0].alias, "lonely");
        assert!(hosts[0].hostname.is_none() && hosts[0].port.is_none());

        // 空输入
        assert!(parse_ssh_config("").is_empty());
        // 只有 `Host` 关键字（无别名）→ 不产出记录
        assert!(parse_ssh_config("Host\n").is_empty());
        // 段落没写完就结束 + 非法端口 + 未知关键字
        let hosts = parse_ssh_config("Host mixed\nName=?\nPort=notaport\nIdentityFile\n");
        assert_eq!(hosts.len(), 1);
        assert!(hosts[0].port.is_none(), "非法端口应留 None 而不是 panic");
        assert!(hosts[0].identity_file.is_none(), "空取值不写入");
        // 纯垃圾行
        assert!(parse_ssh_config("@#$%^&\n\t\n=\n").is_empty());
    }

    /// 补充：关键字大小写不敏感。
    #[test]
    fn keyword_matching_is_case_insensitive() {
        let cfg = "\
host lower
    hOsTnAmE 10.3.0.1
    USER u
    pOrT 22
    IDENTITYFILE '/k f'
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 1);
        let h = &hosts[0];
        assert_eq!(h.hostname.as_deref(), Some("10.3.0.1"));
        assert_eq!(h.user.as_deref(), Some("u"));
        assert_eq!(h.port, Some(22));
        assert_eq!(h.identity_file.as_deref(), Some("/k f"));
    }

    /// 补充：首个 Host 之前的全局默认段 → 单独一条 pattern 记录，不混进主机列表。
    #[test]
    fn leading_global_defaults_become_pattern_entry() {
        let cfg = "\
User globaluser
Port 2022

Host web1
    HostName 10.4.0.1
";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 2, "{hosts:?}");
        assert!(hosts[0].is_pattern);
        assert_eq!(hosts[0].alias, "*");
        assert_eq!(hosts[0].user.as_deref(), Some("globaluser"));
        assert_eq!(hosts[0].port, Some(2022));
        let real: Vec<&SshConfigHost> = hosts.iter().filter(|h| !h.is_pattern).collect();
        assert_eq!(real.len(), 1);
        assert_eq!(real[0].alias, "web1");
    }

    /// 补充：同一段里通配别名与真实别名混写时，只有通配那条被标记。
    #[test]
    fn mixed_aliases_flag_only_wildcards() {
        let cfg = "Host web1 *.example.com !excluded\n    User ops\n";
        let hosts = parse_ssh_config(cfg);
        assert_eq!(hosts.len(), 3);
        assert!(!hosts[0].is_pattern);
        assert!(hosts[1].is_pattern);
        assert!(hosts[2].is_pattern);
    }
}
