/* E5：配置打包（.esshbak 信封）+ WebDAV 云同步通道
 * （移植自 src-tauri/src/backup_sync.rs，包格式与桌面版逐字节兼容）。
 *
 * # .esshbak 信封字节布局（v1，与桌面版同一 MAGIC/注释/分段）
 * ```text
 * magic "ESSHBAK1" | u32le commentLen | comment | u32le wrapLen | wrap:v3:<salt>:<iv>:<tag>:<ct>
 *                  | u32le encLen | enc:v1:<iv>:<tag>:<ct>
 * wrap:v3 = easyssh-core crypto::wrap_dek（Argon2id m=64MiB,t=3,p=1）包裹的 32B 随机包内 DEK
 * enc:v1  = 同一 DEK 对 payload JSON 的 AES-256-GCM 密文（crypto::encrypt_secret）
 * ```
 * payload JSON：`{version:1, createdAt:<unix秒>, app:"easyssh",
 *   data:{config:{...}, knownHosts:{...}}}`——由 ArkTS 组装（会话/分组/快捷命令/
 *   宏/外观按移动端 preferences 形态），Rust 只做信封封装/解封与 WebDAV 传输。
 * 桌面版在 payload 里剥离网关 token/password（strip_gateway_secrets）——该剥离
 * 属 ArkTS 组装侧职责（UI 明确哪些字段敏感），Rust 侧原样加密不窥探内容。
 *
 * 网络层：ureq（阻塞，rustls 纯 Rust TLS，与 tunnel.rs 同源根证书）跑在
 * napi-ohos 内置 tokio worker 上（async napi fn，不阻塞 ArkTS 主线程）。
 * 凭据安全：password 绝不进日志/错误消息（url_for_log 剥 URL userinfo，
 * HTTP 错误只带状态码）。
 *
 * 错误分类前缀（UI 按前缀提示）：
 *   WEBDAV_ARG —— cfg JSON 缺字段/非法
 *   WEBDAV_NET —— WebDAV 服务器 HTTP 状态/传输失败
 *   WEBDAV_IO  —— 响应体读取失败
 *   ESSHBAK    —— 信封格式无效/口令错误/包损坏（跨端互通格式同桌面版）
 */
use std::io::Read;

use napi_derive_ohos::napi;
use serde::Deserialize;

use easyssh_core::config::generate_dek;
use easyssh_core::crypto::{decrypt_secret, encrypt_secret, unwrap_dek, wrap_dek};

use crate::logx;

pub const MAGIC: &[u8; 8] = b"ESSHBAK1";

/// 信封头部结构说明注释（UTF-8，解析方可忽略；与桌面版文本一致保证包字节兼容）
const ENVELOPE_COMMENT: &str = "EasySSH config package v1\n\
     layout: magic(8) | u32le commentLen | comment | u32le wrapLen | wrap:v3 string | u32le encLen | enc:v1 string\n\
     wrap:v3 = Argon2id(m=64MiB,t=3,p=1) passphrase -> KEK, AES-256-GCM wrapped random 32B package DEK (salt 16B random, in-package)\n\
     enc:v1  = AES-256-GCM(payload JSON) with that DEK (nonce 12B random)\n\
     NOTE: keys/ directory is intentionally NOT packaged (DPAPI machine-bound, not migratable).";

/// GET 响应体上限（移动端内存安全；桌面包 <1MB，8MB 足够宽裕）
const PULL_MAX_BYTES: usize = 8 * 1024 * 1024;

pub fn check_passphrase_strength(pw: &str) -> Result<(), String> {
    if pw.chars().count() < 8 {
        return Err("ESSHBAK|口令至少需要 8 位".into());
    }
    Ok(())
}

/// UNIX 秒时钟源（payload.createdAt 用；移动端 payload 由 ArkTS 组装，Rust 侧
/// 单测 envelope_roundtrip 使用；保留供后续 Rust 组装 payload 路径复用）
#[allow(dead_code)]
pub fn unix_secs() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn put_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}

fn get_u32(b: &[u8]) -> Result<u32, String> {
    if b.len() != 4 {
        return Err("ESSHBAK|信封长度字段损坏".into());
    }
    Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
}

/// 打包：payload JSON → 随机 DEK 加密 + 口令包裹 → .esshbak 信封字节
pub fn seal_envelope(payload_json: &str, passphrase: &str) -> Result<Vec<u8>, String> {
    check_passphrase_strength(passphrase)?;
    let dek = generate_dek();
    let wrapped = wrap_dek(&dek, passphrase).map_err(|e| format!("ESSHBAK|wrap 失败: {e}"))?;
    let enc = encrypt_secret(payload_json, &dek).map_err(|e| format!("ESSHBAK|加密失败: {e}"))?;
    let mut out = Vec::new();
    out.extend_from_slice(MAGIC);
    put_u32(&mut out, ENVELOPE_COMMENT.len() as u32);
    out.extend_from_slice(ENVELOPE_COMMENT.as_bytes());
    put_u32(&mut out, wrapped.len() as u32);
    out.extend_from_slice(wrapped.as_bytes());
    put_u32(&mut out, enc.len() as u32);
    out.extend_from_slice(enc.as_bytes());
    Ok(out)
}

/// 解包：校验 magic → 口令解包 DEK（错口令明确报错）→ 解密 payload JSON
pub fn open_envelope(bytes: &[u8], passphrase: &str) -> Result<String, String> {
    let mut cur = 0usize;
    let mut take = |n: usize| -> Result<&[u8], String> {
        if cur + n > bytes.len() {
            return Err("ESSHBAK|信封格式无效(截断)".into());
        }
        let s = &bytes[cur..cur + n];
        cur += n;
        Ok(s)
    };
    if take(8)? != MAGIC {
        return Err("ESSHBAK|不是有效的 .esshbak 文件(magic 不匹配)".into());
    }
    let clen = get_u32(take(4)?)? as usize;
    let _comment = std::str::from_utf8(take(clen)?)
        .map_err(|_| "ESSHBAK|信封注释损坏".to_string())?;
    let wlen = get_u32(take(4)?)? as usize;
    let wrapped = String::from_utf8(take(wlen)?.to_vec())
        .map_err(|_| "ESSHBAK|wrap 段损坏".to_string())?;
    let elen = get_u32(take(4)?)? as usize;
    let enc = String::from_utf8(take(elen)?.to_vec())
        .map_err(|_| "ESSHBAK|enc 段损坏".to_string())?;
    drop(take);
    let dek = unwrap_dek(&wrapped, passphrase)
        .map_err(|e| format!("ESSHBAK|口令错误或包已损坏: {e}"))?;
    decrypt_secret(&enc, &dek).map_err(|e| format!("ESSHBAK|解密失败: {e}"))
}

/* ============================ WebDAV ============================ */

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct WebDavCfg {
    pub url: String,
    pub username: String,
    pub password: String,
    pub filename: String,
}

impl Default for WebDavCfg {
    fn default() -> Self {
        Self {
            url: String::new(),
            username: String::new(),
            password: String::new(),
            filename: default_filename(),
        }
    }
}

fn default_filename() -> String {
    "easyssh-backup.esshbak".into()
}

/// WebDAV URL 归一化拼接：基础 URL 去末尾斜杠 + 子路径去首尾斜杠 + '/' + 文件名
pub fn webdav_join(base: &str, filename: &str) -> String {
    let base = base.trim().trim_end_matches('/');
    let sub = filename.trim().trim_matches('/');
    if sub.is_empty() {
        return base.to_string();
    }
    format!("{base}/{sub}")
}

fn dav_agent() -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout(std::time::Duration::from_secs(30))
        .build()
}

fn dav_auth(username: &str, password: &str) -> Option<String> {
    if username.is_empty() && password.is_empty() {
        return None;
    }
    use base64::Engine;
    Some(format!(
        "Basic {}",
        base64::engine::general_purpose::STANDARD.encode(format!("{username}:{password}"))
    ))
}

fn dav_request(
    cfg: &WebDavCfg,
    method: &str,
    url: &str,
    body: Option<Vec<u8>>,
) -> Result<ureq::Response, String> {
    let agent = dav_agent();
    let mut req = agent.request(method, url);
    if let Some(auth) = dav_auth(&cfg.username, &cfg.password) {
        req = req.set("Authorization", &auth);
    }
    let result = match body {
        Some(b) => req.send_bytes(&b),
        None => req.call(),
    };
    match result {
        Ok(r) => Ok(r),
        Err(ureq::Error::Status(code, _)) => Err(format!(
            "WEBDAV_NET|WebDAV {method} 失败: HTTP {code} {}",
            url_for_log(url)
        )),
        Err(ureq::Error::Transport(t)) => Err(format!("WEBDAV_NET|WebDAV {method} 传输失败: {t}")),
    }
}

/// 日志用 URL：剥掉可能内嵌在 URL 里的 userinfo 凭据
fn url_for_log(url: &str) -> String {
    if let Some(scheme_end) = url.find("://") {
        let rest = &url[scheme_end + 3..];
        if let Some(at) = rest.find('@') {
            let host = &rest[at + 1..];
            if rest[..at].contains(':') && !host.is_empty() && !host.contains('@') {
                return format!("{}://<redacted>@{}", &url[..scheme_end], host);
            }
        }
    }
    url.to_string()
}

/// cfg JSON 解析（url 必填；filename 缺省 easyssh-backup.esshbak；passphrase/data 独立字段）
fn parse_cfg(cfg_json: &str) -> Result<(WebDavCfg, String, Option<String>), String> {
    let v: serde_json::Value =
        serde_json::from_str(cfg_json.trim()).map_err(|e| format!("WEBDAV_ARG|cfgJson 非法 JSON: {e}"))?;
    let mut cfg: WebDavCfg = serde_json::from_value(v.clone())
        .map_err(|e| format!("WEBDAV_ARG|cfg 解析失败: {e}"))?;
    if cfg.url.trim().is_empty() {
        return Err("WEBDAV_ARG|cfg.url 缺失".into());
    }
    cfg.filename = v
        .get("filename")
        .and_then(|x| x.as_str())
        .filter(|s| !s.trim().is_empty())
        .unwrap_or("easyssh-backup.esshbak")
        .to_string();
    let passphrase = v
        .get("passphrase")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .to_string();
    // data：payload JSON 字符串（推）；直接给 JSON 对象也可，此处序列化归一
    let data = match v.get("data") {
        None | Some(serde_json::Value::Null) => None,
        Some(serde_json::Value::String(s)) => Some(s.clone()),
        Some(other) => Some(other.to_string()),
    };
    Ok((cfg, passphrase, data))
}

/// ArkTS 入口：webdavPush(cfgJson) —— 配置打包 + WebDAV PUT。
/// cfg JSON：{url, username?, password?, filename?, passphrase, data}
///   - data：ArkTS 组装好的 payload JSON **字符串**（version/createdAt/app/data 结构，
///     见模块头；桌面版 do_export 组装逻辑的移动端对应物由 UI 偏好数据生成）。
///   - passphrase：信封口令（≥8 位；与桌面 .esshbak 同格式，可跨端互相解包）。
/// 服务端目录 404/409 时自动 MKCOL 兜底重试一次（桌面版同语义）。
/// 返回 JSON {ok,bytes,filename,urlRedacted}。
#[napi]
pub async fn webdav_push(cfg_json: String) -> napi_ohos::Result<String> {
    let (cfg, passphrase, data) = parse_cfg(&cfg_json).map_err(|e| logx::napi_err("webdavPush", e))?;
    let data_str = match data {
        None => {
            return Err(logx::napi_err(
                "webdavPush",
                "WEBDAV_ARG|cfg.data 缺失（payload JSON 字符串）",
            ))
        }
        Some(s) => s,
    };
    if data_str.trim().is_empty() {
        return Err(logx::napi_err("webdavPush", "WEBDAV_ARG|cfg.data 为空"));
    }
    // spawn_blocking 会 move cfg，日志所需字段提前取出（cfg.password 不进日志）
    let push_filename = cfg.filename.clone();

    let (sealed_len, file_url) =
        tokio::task::spawn_blocking(move || -> Result<(usize, String), String> {
            let sealed = seal_envelope(&data_str, &passphrase)?;
            let file_url = webdav_join(&cfg.url, &cfg.filename);
            match dav_request(&cfg, "PUT", &file_url, Some(sealed.clone())) {
                Ok(r) => {
                    let code = r.status();
                    if (200..300).contains(&code) {
                        return Ok((sealed.len(), file_url));
                    }
                    Err(format!("WEBDAV_NET|WebDAV PUT 失败: HTTP {code}"))
                }
                Err(e) => {
                    let needs_mkdir = e.contains("HTTP 404") || e.contains("HTTP 409");
                    if !needs_mkdir {
                        return Err(e);
                    }
                    // 尝试创建父目录后重试一次
                    let dir_url = webdav_join(&cfg.url, "");
                    let _ = dav_request(&cfg, "MKCOL", &dir_url, None);
                    let r = dav_request(&cfg, "PUT", &file_url, Some(sealed.clone()))?;
                    let code = r.status();
                    if (200..300).contains(&code) {
                        Ok((sealed.len(), file_url))
                    } else {
                        Err(format!("WEBDAV_NET|WebDAV PUT 失败(已尝试 MKCOL): HTTP {code}"))
                    }
                }
            }
        })
        .await
        .map_err(|e| logx::napi_err("webdavPush", format!("WEBDAV_IO|内部任务失败: {e}")))?
        .map_err(|e| logx::napi_err("webdavPush", e))?;

    logx::info(&format!(
        "webdavPush: {} ({} bytes envelope) → {}",
        push_filename,
        sealed_len,
        url_for_log(&file_url)
    ));
    Ok(serde_json::json!({
        "ok": true,
        "bytes": sealed_len,
        "filename": push_filename,
        "urlRedacted": url_for_log(&file_url),
    })
    .to_string())
}

/// ArkTS 入口：webdavPull(cfgJson) —— WebDAV GET + 信封解密。
/// cfg JSON：{url, username?, password?, filename?, passphrase}
/// 返回 payload JSON **字符串**（ ArkTS 自行 parse 后按 merge/replace 决策合并进
/// preferences；桌面版 import_report/merge_sessions 的保守合并逻辑属于 UI 决策面，
/// 移动端由 UI 层实现，Rust 只保证解出的 payload 与桌面版逐字段一致）。
/// 失败 Err(WEBDAV_NET/WEBDAV_IO/ESSHBAK 前缀文本)。
#[napi]
pub async fn webdav_pull(cfg_json: String) -> napi_ohos::Result<String> {
    let (cfg, passphrase, _data) = parse_cfg(&cfg_json).map_err(|e| logx::napi_err("webdavPull", e))?;
    if passphrase.is_empty() {
        return Err(logx::napi_err(
            "webdavPull",
            "WEBDAV_ARG|cfg.passphrase 缺失（解包必需）",
        ));
    }
    let pull_filename = cfg.filename.clone();
    let pull_url = cfg.url.clone();

    let payload = tokio::task::spawn_blocking(move || -> Result<String, String> {
        let file_url = webdav_join(&cfg.url, &cfg.filename);
        let resp = dav_request(&cfg, "GET", &file_url, None)?;
        // 读响应体（带上限防内存失控；into_reader 后 take 限读）
        let mut buf = Vec::new();
        let mut limited = resp.into_reader().take(PULL_MAX_BYTES as u64 + 1);
        limited
            .read_to_end(&mut buf)
            .map_err(|e| format!("WEBDAV_IO|WebDAV 下载读取失败: {e}"))?;
        if buf.is_empty() {
            return Err("WEBDAV_NET|WebDAV 远端文件为空".into());
        }
        if buf.len() > PULL_MAX_BYTES {
            return Err(format!("WEBDAV_IO|远端包超过 {}MB 上限", PULL_MAX_BYTES / 1024 / 1024));
        }
        open_envelope(&buf, &passphrase)
    })
    .await
    .map_err(|e| logx::napi_err("webdavPull", format!("WEBDAV_IO|内部任务失败: {e}")))?
    .map_err(|e| logx::napi_err("webdavPull", e))?;

    logx::info(&format!(
        "webdavPull: {} ({} bytes payload) ← {}",
        pull_filename,
        payload.len(),
        url_for_log(&webdav_join(&pull_url, &pull_filename))
    ));
    Ok(payload)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(host: &str, port: u64, user: &str) -> serde_json::Value {
        serde_json::json!({ "host": host, "port": port, "username": user })
    }

    #[test]
    fn envelope_roundtrip() {
        let payload = serde_json::json!({
            "version": 1, "createdAt": unix_secs(), "app": "easyssh",
            "data": { "config": { "sessions": [s("a", 22, "u")] }, "knownHosts": {"a:22": "fp1"} }
        });
        let bytes = seal_envelope(&payload.to_string(), "strong-pass-1").unwrap();
        assert!(bytes.starts_with(MAGIC));
        let back = open_envelope(&bytes, "strong-pass-1").unwrap();
        let v: serde_json::Value = serde_json::from_str(&back).unwrap();
        assert_eq!(v["app"], "easyssh");
        assert_eq!(v["data"]["knownHosts"]["a:22"], "fp1");
        let err = open_envelope(&bytes, "wrong-passphrase").unwrap_err();
        assert!(err.contains("口令错误"), "got: {err}");
        let mut bad = bytes.clone();
        bad[0] = b'X';
        assert!(open_envelope(&bad, "strong-pass-1").is_err());
        assert!(open_envelope(&bytes[..bytes.len() - 3], "strong-pass-1").is_err());
    }

    #[test]
    fn short_passphrase_rejected() {
        assert!(seal_envelope("{}", "short").is_err());
        assert!(seal_envelope("{}", "12345678").is_ok());
    }

    #[test]
    fn webdav_url_normalization() {
        assert_eq!(
            webdav_join("https://dav.example.com/dav/", "easyssh-backup.esshbak"),
            "https://dav.example.com/dav/easyssh-backup.esshbak"
        );
        assert_eq!(
            webdav_join("https://dav.example.com", "sub/easyssh-backup.esshbak"),
            "https://dav.example.com/sub/easyssh-backup.esshbak"
        );
        assert_eq!(webdav_join(" https://x.com/dir ", " /f.bin "), "https://x.com/dir/f.bin");
        assert_eq!(webdav_join("https://x.com/", "/"), "https://x.com");
    }

    #[test]
    fn cfg_parsing_defaults() {
        let (cfg, pass, data) =
            parse_cfg(r#"{"url":"https://dav.example.com/","passphrase":"12345678"}"#).unwrap();
        assert_eq!(cfg.filename, "easyssh-backup.esshbak");
        assert_eq!(pass, "12345678");
        assert!(data.is_none());
        // data 直接给对象也可（自动序列化归一）
        let (_, _, d2) = parse_cfg(r#"{"url":"u","data":{"version":1}}"#).unwrap();
        assert_eq!(d2.as_deref(), Some(r#"{"version":1}"#));
        assert!(parse_cfg(r#"{"filename":"x"}"#).is_err());
    }
}
