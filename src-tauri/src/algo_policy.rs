/* EasySSH v5.4 / 方案 §3.2①：SSH 算法白名单 + 兼容模式开关（compat_mode）
 *
 * 设计依据：docs/design/ssh-algo-whitelist-design.md（结论已定，本文件只落码）。
 *
 * 关键事实（russh 0.45.0，均取自本地 registry 源码，非凭印象）：
 * - `negotiation.rs:44-55`：`Preferred` 五字段（kex/key/cipher/mac/compression）
 *   全为 `Cow<'static, [Name]>` 公开可写；
 * - `negotiation.rs:70-119`：`Preferred::DEFAULT` 的 key 无 `ssh-rsa`、cipher 无 CBC、
 *   kex 无 group1 —— 库默认已是白名单态；**但 `HMAC_ORDER`（:89-96）仍含 hmac-sha1 /
 *   hmac-sha1-etm**，这是本模块相对库默认的**唯一增量收紧**；
 * - `client/mod.rs:1399-1409,1420-1431`：`client::Config.preferred` 公开字段，默认填 DEFAULT。
 *
 * 接入纪律（两处必须同一实现，不得各写一份）：
 * - 直连：`ssh.rs::connect` → `client::Config { preferred: preferred_for(mode), .. }`
 * - 跳板链：`net.rs::hop_config(mode)` → 同样调用 `preferred_for(mode)`
 */
use std::borrow::Cow;

use russh::keys::key;
use russh::{cipher, compression, kex, mac};

/// 协商失败时给用户的可操作提示（Phase 1：错误信息里直接附一句）。
pub const LEGACY_HINT: &str =
    "该服务器可能仅支持旧算法；可在会话设置中启用兼容模式（compat_mode=legacy）后重试";

/// 算法模式：strict（默认，白名单）/ legacy（在老服务器上回补被禁旧算法）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum CompatMode {
    /// 白名单：禁 ssh-rsa / CBC / 3des / arcfour / group1 / group14-sha1 / hmac-sha1
    #[default]
    Strict,
    /// 兼容：在 strict 基础上追加旧算法（仅用于老服务器，绝不自动启用）
    Legacy,
}

impl CompatMode {
    /// 宽松解析：空/未知值一律按 strict（避免前端传脏值导致连接直接失败）。
    pub fn parse(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "legacy" | "compat" | "old" | "loose" => CompatMode::Legacy,
            _ => CompatMode::Strict,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            CompatMode::Strict => "strict",
            CompatMode::Legacy => "legacy",
        }
    }
}

impl<'de> serde::Deserialize<'de> for CompatMode {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let raw = <String as serde::Deserialize>::deserialize(d)?;
        Ok(CompatMode::parse(&raw))
    }
}

impl serde::Serialize for CompatMode {
    fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(self.as_str())
    }
}

/* ---------------- strict 白名单（显式下发，消除"库默认漂移"风险） ---------------- */

/// KEX：与 `negotiation.rs:70-79 SAFE_KEX_ORDER` 同集；**禁** group1-sha1 / group14-sha1。
const STRICT_KEX: &[kex::Name] = &[
    kex::CURVE25519,                          // kex/mod.rs:98
    kex::CURVE25519_PRE_RFC_8731,             // kex/mod.rs:100
    kex::DH_G16_SHA512,                       // kex/mod.rs:108
    kex::DH_G14_SHA256,                       // kex/mod.rs:106
    kex::EXTENSION_SUPPORT_AS_CLIENT,         // kex/mod.rs:118
    kex::EXTENSION_SUPPORT_AS_SERVER,         // kex/mod.rs:120
    kex::EXTENSION_OPENSSH_STRICT_KEX_AS_CLIENT, // kex/mod.rs:122
    kex::EXTENSION_OPENSSH_STRICT_KEX_AS_SERVER, // kex/mod.rs:124
];

/// host key / 公钥算法：**保留** rsa-sha2-256/512（RSA+SHA2），**禁** ssh-rsa（RSA+SHA1）。
const STRICT_KEY: &[key::Name] = &[
    key::ED25519,              // russh-keys key.rs:45
    key::ECDSA_SHA2_NISTP256,  // key.rs:39
    key::ECDSA_SHA2_NISTP521,  // key.rs:43
    key::RSA_SHA2_256,         // key.rs:49
    key::RSA_SHA2_512,         // key.rs:47
];

/// cipher：禁全部 CBC / 3des / arcfour（arcfour 在 russh 0.45 无实现，天然不存在）。
const STRICT_CIPHER: &[cipher::Name] = &[
    cipher::CHACHA20_POLY1305, // cipher/mod.rs:91
    cipher::AES_256_GCM,      // cipher/mod.rs:89（0.45 只有 256 档 GCM）
    cipher::AES_256_CTR,      // cipher/mod.rs:87
    cipher::AES_192_CTR,      // cipher/mod.rs:79
    cipher::AES_128_CTR,      // cipher/mod.rs:77
];

/// MAC：**剔除 hmac-sha1 / hmac-sha1-etm**（本任务相对库默认的关键收紧）。
const STRICT_MAC: &[mac::Name] = &[
    mac::HMAC_SHA512_ETM, // mac/mod.rs:76
    mac::HMAC_SHA256_ETM, // mac/mod.rs:74
    mac::HMAC_SHA512,     // mac/mod.rs:70
    mac::HMAC_SHA256,     // mac/mod.rs:68
];

/// compression：仅 none（zlib 即使编译进来也不默认开）。
const STRICT_COMPRESSION: &[compression::Name] = &[compression::NONE]; // compression.rs:43

/* ---------------- legacy 追加项（只回补"库里本来就有实现"的旧算法） ---------------- */

const LEGACY_EXTRA_KEX: &[kex::Name] = &[
    kex::DH_G14_SHA1, // kex/mod.rs:104（2048bit group + SHA-1）
    kex::DH_G1_SHA1,  // kex/mod.rs:102（1024bit group，最弱，放最后）
];

const LEGACY_EXTRA_KEY: &[key::Name] = &[
    key::SSH_RSA, // key.rs:53（RSA + SHA-1）
];

const LEGACY_EXTRA_CIPHER: &[cipher::Name] = &[
    cipher::AES_256_CBC,  // cipher/mod.rs:85
    cipher::AES_192_CBC,  // cipher/mod.rs:83
    cipher::AES_128_CBC,  // cipher/mod.rs:81
    cipher::TRIPLE_DES_CBC, // cipher/mod.rs:75
];

const LEGACY_EXTRA_MAC: &[mac::Name] = &[
    mac::HMAC_SHA1_ETM, // mac/mod.rs:72
    mac::HMAC_SHA1,     // mac/mod.rs:66
];

/// 单一入口：模式 → `russh::Preferred`（直连与跳板链共用，禁止各写一份）。
pub fn preferred_for(mode: CompatMode) -> russh::Preferred {
    match mode {
        CompatMode::Strict => russh::Preferred {
            kex: Cow::Borrowed(STRICT_KEX),
            key: Cow::Borrowed(STRICT_KEY),
            cipher: Cow::Borrowed(STRICT_CIPHER),
            mac: Cow::Borrowed(STRICT_MAC),
            compression: Cow::Borrowed(STRICT_COMPRESSION),
        },
        CompatMode::Legacy => {
            fn extend<T: Clone>(base: &[T], extra: &[T]) -> Cow<'static, [T]> {
                let mut v = base.to_vec();
                v.extend_from_slice(extra);
                Cow::Owned(v)
            }
            russh::Preferred {
                kex: extend(STRICT_KEX, LEGACY_EXTRA_KEX),
                key: extend(STRICT_KEY, LEGACY_EXTRA_KEY),
                cipher: extend(STRICT_CIPHER, LEGACY_EXTRA_CIPHER),
                mac: extend(STRICT_MAC, LEGACY_EXTRA_MAC),
                compression: Cow::Borrowed(STRICT_COMPRESSION),
            }
        }
    }
}

/* ---------------- 协商失败 → 可操作提示（Phase 1） ---------------- */

/// 协商类错误类别（`None` = 非协商错误）。
/// 变体出处：russh-0.45.0 `lib.rs:170,174,178,182,186,190`。
pub fn negotiation_category(e: &russh::Error) -> Option<&'static str> {
    match e {
        russh::Error::NoCommonKexAlgo => Some("kex"),          // lib.rs:174
        russh::Error::NoCommonKeyAlgo => Some("key"),          // lib.rs:178
        russh::Error::NoCommonCipher => Some("cipher"),        // lib.rs:182
        russh::Error::NoCommonMac => Some("mac"),              // lib.rs:190
        russh::Error::NoCommonCompression => Some("compression"), // lib.rs:186
        russh::Error::UnknownAlgo => Some("unknown"),          // lib.rs:170
        _ => None,
    }
}

/// 连接错误落地文案：协商失败时附一句可操作提示，其余原样转字符串。
pub fn describe_connect_error(e: &russh::Error) -> String {
    match negotiation_category(e) {
        Some(cat) => format!("算法协商失败（{cat}）: {e}。{LEGACY_HINT}"),
        None => e.to_string(),
    }
}

/* ---------------- 单元测试 ---------------- */
#[cfg(test)]
mod tests {
    use super::*;

    fn strs<T: AsRef<str>>(v: &[T]) -> Vec<String> {
        v.iter().map(|n| n.as_ref().to_string()).collect()
    }

    #[test]
    fn strict_key_keeps_rsa_sha2_but_bans_ssh_rsa() {
        let p = preferred_for(CompatMode::Strict);
        let key = strs(&p.key);
        assert!(!key.iter().any(|n| n == "ssh-rsa"), "strict 不应含 ssh-rsa: {key:?}");
        assert!(key.iter().any(|n| n == "rsa-sha2-256"), "strict 应含 rsa-sha2-256: {key:?}");
        assert!(key.iter().any(|n| n == "rsa-sha2-512"), "strict 应含 rsa-sha2-512: {key:?}");
        assert!(key.iter().any(|n| n == "ssh-ed25519"), "strict 应含 ssh-ed25519: {key:?}");
        // 反向：库的 ssh-rsa 常量确实存在（证明"不含"是因为我们没放，而不是常量不存在）
        assert_eq!(key::SSH_RSA.as_ref(), "ssh-rsa");
    }

    #[test]
    fn strict_cipher_bans_cbc_arcfour_3des() {
        let p = preferred_for(CompatMode::Strict);
        let ci = strs(&p.cipher);
        for n in &ci {
            let low = n.to_ascii_lowercase();
            assert!(!low.contains("cbc"), "strict cipher 不应含 CBC: {n}");
            assert!(!low.contains("arcfour"), "strict cipher 不应含 arcfour: {n}");
            assert!(!low.contains("3des"), "strict cipher 不应含 3des: {n}");
        }
        assert!(ci.iter().any(|n| n == "chacha20-poly1305@openssh.com"), "{ci:?}");
        assert!(ci.iter().any(|n| n == "aes256-ctr"), "{ci:?}");
    }

    #[test]
    fn strict_kex_bans_group1_and_group14_sha1() {
        let p = preferred_for(CompatMode::Strict);
        let k = strs(&p.kex);
        // 注意：不能用 `contains("group1")` —— `diffie-hellman-group16-sha512` 也含子串 "group1"
        // （本断言第一版就踩了这个假阳性，见交付自报）。这里按完整算法名 / 前缀精确判。
        assert!(
            !k.iter().any(|n| n == "diffie-hellman-group1-sha1"),
            "strict kex 不应含 group1-sha1: {k:?}"
        );
        assert!(
            !k.iter().any(|n| n.starts_with("diffie-hellman-group1-")),
            "strict kex 不应含任何 group1 变体: {k:?}"
        );
        assert!(
            !k.iter().any(|n| n == "diffie-hellman-group14-sha1"),
            "strict kex 不应含 group14-sha1: {k:?}"
        );
        assert!(k.iter().any(|n| n == "curve25519-sha256"), "{k:?}");
        assert!(k.iter().any(|n| n == "curve25519-sha256@libssh.org"), "{k:?}");
        assert!(k.iter().any(|n| n == "diffie-hellman-group14-sha256"), "{k:?}");
        assert!(k.iter().any(|n| n == "diffie-hellman-group16-sha512"), "{k:?}");
        // 反向：库的 group1 常量确实存在（证明"不含"是策略选择，不是常量不存在）
        assert_eq!(kex::DH_G1_SHA1.as_ref(), "diffie-hellman-group1-sha1");
    }

    #[test]
    fn strict_mac_bans_hmac_sha1() {
        let p = preferred_for(CompatMode::Strict);
        let m = strs(&p.mac);
        // 本任务的关键增量：russh 0.45 默认 HMAC_ORDER 含 hmac-sha1（negotiation.rs:89-96）
        assert!(
            !m.iter().any(|n| n.starts_with("hmac-sha1")),
            "strict mac 不应含 hmac-sha1*: {m:?}"
        );
        assert!(m.iter().any(|n| n == "hmac-sha2-256"), "{m:?}");
        assert!(m.iter().any(|n| n == "hmac-sha2-512"), "{m:?}");
        assert!(m.iter().any(|n| n == "hmac-sha2-256-etm@openssh.com"), "{m:?}");
        // 反向：库常量确实存在（证明"不含"是策略选择）
        assert_eq!(mac::HMAC_SHA1.as_ref(), "hmac-sha1");
    }

    #[test]
    fn strict_compression_is_none_only() {
        let p = preferred_for(CompatMode::Strict);
        let c = strs(&p.compression);
        assert_eq!(c, vec!["none".to_string()]);
    }

    #[test]
    fn legacy_is_superset_of_strict() {
        let s = preferred_for(CompatMode::Strict);
        let l = preferred_for(CompatMode::Legacy);
        // 逐项断言：strict 的每一项都必须出现在 legacy 中（legacy = 超集）
        for n in s.kex.iter() {
            assert!(l.kex.contains(n), "legacy kex 缺 strict 项: {n:?}");
        }
        for n in s.key.iter() {
            assert!(l.key.contains(n), "legacy key 缺 strict 项: {n:?}");
        }
        for n in s.cipher.iter() {
            assert!(l.cipher.contains(n), "legacy cipher 缺 strict 项: {n:?}");
        }
        for n in s.mac.iter() {
            assert!(l.mac.contains(n), "legacy mac 缺 strict 项: {n:?}");
        }
        for n in s.compression.iter() {
            assert!(l.compression.contains(n), "legacy compression 缺 strict 项: {n:?}");
        }
    }

    #[test]
    fn legacy_appends_only_library_supported_old_algos() {
        let l = preferred_for(CompatMode::Legacy);
        assert!(l.key.contains(&key::SSH_RSA));
        assert!(l.cipher.contains(&cipher::AES_256_CBC));
        assert!(l.cipher.contains(&cipher::AES_192_CBC));
        assert!(l.cipher.contains(&cipher::AES_128_CBC));
        assert!(l.cipher.contains(&cipher::TRIPLE_DES_CBC));
        assert!(l.kex.contains(&kex::DH_G14_SHA1));
        assert!(l.kex.contains(&kex::DH_G1_SHA1));
        assert!(l.mac.contains(&mac::HMAC_SHA1));
        assert!(l.mac.contains(&mac::HMAC_SHA1_ETM));
        // legacy 仍然不许出现库里没实现的算法：arcfour 无常量，不可能被加入
        assert!(!strs(&l.cipher).iter().any(|n| n.contains("arcfour")));
    }

    #[test]
    fn compat_mode_parsing_and_default() {
        assert_eq!(CompatMode::default(), CompatMode::Strict);
        assert_eq!(CompatMode::parse("legacy"), CompatMode::Legacy);
        assert_eq!(CompatMode::parse(" LEGACY "), CompatMode::Legacy);
        assert_eq!(CompatMode::parse(""), CompatMode::Strict);
        assert_eq!(CompatMode::parse("whatever"), CompatMode::Strict);
        // serde：缺省字段 → strict；显式 legacy → legacy
        #[derive(serde::Deserialize)]
        struct T {
            #[serde(default)]
            compat_mode: CompatMode,
        }
        let a: T = serde_json::from_str("{}").unwrap();
        assert_eq!(a.compat_mode, CompatMode::Strict);
        let b: T = serde_json::from_str(r#"{"compat_mode":"legacy"}"#).unwrap();
        assert_eq!(b.compat_mode, CompatMode::Legacy);
    }

    #[test]
    fn negotiation_error_gets_actionable_hint() {
        let msg = describe_connect_error(&russh::Error::NoCommonKexAlgo);
        assert!(msg.contains("算法协商失败（kex）"), "{msg}");
        assert!(msg.contains("compat_mode=legacy"), "提示应指出开关名: {msg}");
        assert!(msg.contains(LEGACY_HINT), "{msg}");
        assert_eq!(negotiation_category(&russh::Error::NoCommonMac), Some("mac"));
        // 非协商错误不附提示
        assert!(negotiation_category(&russh::Error::Disconnect).is_none());
        assert_eq!(
            describe_connect_error(&russh::Error::Disconnect),
            russh::Error::Disconnect.to_string()
        );
    }
}
