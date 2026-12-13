/* E5：fwknop 风格 SPA 单包授权——包构造（移植自 src-tauri/src/spa.rs，R-20261122-002）。
 *
 * 包构造经 libfko（fwknop 官方 C 库 2.6.10，build.rs 静态编入）输出 fwknop 原生线
 * 格式：Rijndael-256-CBC + OpenSSL Salted__ 盐 + 连续无填充 base64 + 明文摘要
 * "rand:user:ts:ver:1:<access b64>:<sha256 b64>" + 尾部 HMAC-SHA256，与 fwknopd
 * 逐字节互通（Windows 侧已真机回归验证；移动端同密钥同参数产物一致）。
 *
 * 密钥语义（fwknop 原生）：
 *  · 32 字节 base64 字符串（fwknop --key-gen 输出样式）→ 解码后的原始 32B 字节
 *    作为密钥（等价服务器 access.conf 的 KEY_BASE64:/HMAC_KEY_BASE64:）；
 *  · 其他字符串 → 原样 ASCII 字节作为口令（等价 KEY:/HMAC_KEY:）。
 */
use std::ffi::CString;
use std::os::raw::c_int;

use base64::Engine;

use crate::fko_ffi as ffi;

/// fwknop 密钥取值：若字符串恰为 32 字节 base64（--key-gen 输出样式），
/// 解码取原始字节；否则按 ASCII 口令原样使用。
pub fn key_bytes(s: &str) -> Vec<u8> {
    if let Ok(raw) = base64::engine::general_purpose::STANDARD.decode(s.trim()) {
        if raw.len() == 32 {
            return raw;
        }
    }
    s.as_bytes().to_vec()
}

/// 构造 SPA 包（fwknop 原生格式 base64 字符串字节）。
/// key/hmac_key 为 fwknop 原生语义（见模块头注释）；open_ports 如 "tcp/22"
/// （可逗号分隔多个）；timeout 为 fwknop client_timeout（与服务器开门保持
/// 秒数对齐，同 KnockCfg.fw_timeout）。
/// （unused_assignments：'build 块内 ret 在每个 break 前赋值、统一出口读取，
/// 与桌面版 spa.rs 同款控制流，初始值按约定永不读取。）
#[allow(unused_assignments)]
pub fn build_packet(
    key: &str,
    hmac_key: &str,
    open_ports: &str,
    timeout: u64,
) -> Result<Vec<u8>, String> {
    if key.is_empty() || hmac_key.is_empty() {
        return Err("SPA 密钥/HMAC 密钥为空".into());
    }
    unsafe {
        let mut ctx: ffi::fko_ctx_t = std::ptr::null_mut();
        let rc = ffi::fko_new(&mut ctx);
        if rc != ffi::FKO_SUCCESS {
            return Err(format!("fko_new 失败: {}", ffi::fko_err(rc)));
        }
        let mut ret = Err(String::new());
        'build: {
            let msg = CString::new(format!("127.0.0.1,{open_ports}"))
                .map_err(|_| "open_ports 含 NUL 字符".to_string());
            let msg = match msg {
                Ok(m) => m,
                Err(e) => {
                    ret = Err(e);
                    break 'build;
                }
            };
            let rc = ffi::fko_set_spa_message(ctx, msg.as_ptr());
            if rc != ffi::FKO_SUCCESS {
                ret = Err(format!(
                    "fko_set_spa_message 失败({open_ports}): {}",
                    ffi::fko_err(rc)
                ));
                break 'build;
            }
            let rc = ffi::fko_set_spa_client_timeout(
                ctx,
                timeout.clamp(0, i32::MAX as u64) as c_int,
            );
            if rc != ffi::FKO_SUCCESS {
                ret = Err(format!("fko_set_spa_client_timeout 失败: {}", ffi::fko_err(rc)));
                break 'build;
            }
            let rc = ffi::fko_set_spa_digest_type(ctx, ffi::FKO_DIGEST_SHA256);
            if rc != ffi::FKO_SUCCESS {
                ret = Err(format!("fko_set_spa_digest_type 失败: {}", ffi::fko_err(rc)));
                break 'build;
            }
            let rc = ffi::fko_set_spa_hmac_type(ctx, ffi::FKO_HMAC_SHA256);
            if rc != ffi::FKO_SUCCESS {
                ret = Err(format!("fko_set_spa_hmac_type 失败: {}", ffi::fko_err(rc)));
                break 'build;
            }
            let kb = key_bytes(key);
            let hb = key_bytes(hmac_key);
            let rc = ffi::fko_spa_data_final(
                ctx,
                kb.as_ptr() as *const _,
                kb.len() as c_int,
                hb.as_ptr() as *const _,
                hb.len() as c_int,
            );
            if rc != ffi::FKO_SUCCESS {
                ret = Err(format!("fko_spa_data_final 失败: {}", ffi::fko_err(rc)));
                break 'build;
            }
            let mut data: *mut std::os::raw::c_char = std::ptr::null_mut();
            let rc = ffi::fko_get_spa_data(ctx, &mut data);
            if rc != ffi::FKO_SUCCESS || data.is_null() {
                ret = Err(format!("fko_get_spa_data 失败: {}", ffi::fko_err(rc)));
                break 'build;
            }
            let s = std::ffi::CStr::from_ptr(data).to_string_lossy().into_owned();
            ret = Ok(s.into_bytes());
        }
        ffi::fko_destroy(ctx);
        ret
    }
}

/// 解析校验（发送前自检/诊断用：仅验证线格式，不回解密文）。
pub fn packet_format_ok(packet: &[u8]) -> Result<(), String> {
    let s = std::str::from_utf8(packet)
        .map_err(|_| "包非 UTF-8/base64".to_string())?;
    if s.contains('=') {
        return Err("fwknop 线格式 base64 不应带 '=' 填充".into());
    }
    if !s
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '+' || c == '/')
    {
        return Err("包含 base64 字符集之外的字符".into());
    }
    // 密文段（Salted__ b64 剥前缀后）至少 40 字符 + HMAC-SHA256 b64 约 43 字符
    if s.len() < 80 {
        return Err(format!("包过短({} 字符)", s.len()));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn key_semantics_b64_vs_ascii() {
        assert_eq!(key_bytes("plain-passphrase"), b"plain-passphrase");
        assert_eq!(key_bytes("not-base64!!"), b"not-base64!!");
        let b64k = base64::engine::general_purpose::STANDARD.encode([7u8; 32]);
        assert_eq!(key_bytes(&b64k).len(), 32);
    }

    #[test]
    fn invalid_inputs_rejected() {
        assert!(build_packet("", "h", "tcp/22", 30).is_err());
        assert!(build_packet("k", "", "tcp/22", 30).is_err());
        assert!(build_packet("k", "h", "not-a-port-spec!!", 30).is_err());
        assert!(build_packet("k", "h", "tcp/99999", 30).is_err());
    }

    // 完整 build_packet 线格式回归依赖 vendored libfko（Windows host check 由
    // build.rs 的 WIN32 分支编译，与 src-tauri 同源）——knock.rs 单测覆盖。
}
