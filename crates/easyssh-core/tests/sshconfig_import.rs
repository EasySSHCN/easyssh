//! 方案 §1.4② 集成测：产品导入链路必须保留 IdentityFile / 引号路径 / ProxyJump，
//! 且 `Host *` 等通配段不得作为主机导入。
//!
//! 被测函数 = 产品命令 `import_ssh_config_text` 直接调用的
//! `easyssh_core::sshconfig::parse_importable_hosts`（不是测试自造的解析）。

use easyssh_core::sshconfig::parse_importable_hosts;

const SAMPLE: &str = r#"
# 全局默认（通配段，不得导入）
Host *
    ServerAliveInterval 30

Host prod-web
    HostName 10.1.2.3
    User deploy
    Port 2202
    IdentityFile "C:\Users\me\.ssh\my key"
    ProxyJump bastion

Host bastion
    HostName bastion.example.com
    User jump
    IdentityFile ~/.ssh/id_ed25519

Host staging *.internal !excluded
    User stg
"#;

#[test]
fn import_keeps_identity_file_with_quoted_spaces() {
    let hosts = parse_importable_hosts(SAMPLE);
    let prod = hosts.iter().find(|h| h.alias == "prod-web").expect("prod-web 应被导入");
    assert_eq!(prod.identity_file.as_deref(), Some(r"C:\Users\me\.ssh\my key"), "引号路径必须保留空格");
    assert_eq!(prod.hostname.as_deref(), Some("10.1.2.3"));
    assert_eq!(prod.user.as_deref(), Some("deploy"));
    assert_eq!(prod.port, Some(2202));
}

#[test]
fn import_keeps_proxy_jump_and_second_host() {
    let hosts = parse_importable_hosts(SAMPLE);
    let prod = hosts.iter().find(|h| h.alias == "prod-web").unwrap();
    assert_eq!(prod.proxy_jump.as_deref(), Some("bastion"), "ProxyJump 必须保留");
    let bastion = hosts.iter().find(|h| h.alias == "bastion").expect("bastion 应被导入");
    assert_eq!(bastion.identity_file.as_deref(), Some("~/.ssh/id_ed25519"));
}

#[test]
fn wildcard_hosts_are_not_imported() {
    let hosts = parse_importable_hosts(SAMPLE);
    assert!(!hosts.iter().any(|h| h.alias == "*"), "Host * 不得作为主机导入");
    assert!(!hosts.iter().any(|h| h.alias.contains('*') || h.alias.contains('?')), "通配别名不得导入");
    assert!(!hosts.iter().any(|h| h.alias.starts_with('!')), "否定别名不得导入");
    // 具体主机仍在：prod-web / bastion（staging 因混写通配被标 pattern 后过滤）
    assert!(hosts.iter().any(|h| h.alias == "prod-web"));
    assert!(hosts.iter().any(|h| h.alias == "bastion"));
}

#[test]
fn malformed_config_still_yields_garbage_free_result() {
    let hosts = parse_importable_hosts("Host lonely\nPort notaport\nIdentityFile\n");
    assert_eq!(hosts.len(), 1);
    assert_eq!(hosts[0].alias, "lonely");
    assert_eq!(hosts[0].port, None);
    assert_eq!(hosts[0].identity_file, None);
}
