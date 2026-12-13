/*! 安卓 OTA 清单离线 Ed25519 签名工具（发布机专用，`--features cli-tools` 才构建）。
 *
 * 用法：
 * ```text
 * ota-sign --keygen <私钥文件>            生成 Ed25519 密钥对：私钥(32B 种子 base64)写入文件，
 *                                         打印公钥(base64/hex) + 指纹（公钥要填进客户端 ota.rs）
 * ota-sign sign <manifest.json> <私钥文件> [--out 输出.json]
 *                                         读清单 → 规范化 → 签名 → 写回 signature 字段
 * ota-sign verify <manifest.json> <公钥base64>
 *                                         本地自检：验证一份已签名清单（发布后 smoke）
 * ```
 *
 * 与客户端共用 `src/ota_canon.rs` 的 `canonical_message()`，签名与验签逐字节一致。
 * 私钥文件仅发布机持有（与桌面版 `docs/v5/update-sign-private.key` 分开管理）：
 * 勿入库、勿进源码包/CI；默认路径见 `scripts/android-ota-publish.ps1`。
 */
#[path = "../ota_canon.rs"]
mod ota_canon;

use std::io::Write;

use ota_canon::{b64d, b64e, OtaManifest, OTA_SIG_FIELD};

/// 私钥文件：单行 base64（32 字节种子），允许前置 `#` 注释行（与 essh-sign 同格式）
fn read_seed(path: &str) -> Result<Vec<u8>, String> {
    let raw = std::fs::read_to_string(path).map_err(|e| format!("读取私钥文件失败: {e}"))?;
    let line = raw
        .lines()
        .map(|l| l.trim())
        .find(|l| !l.is_empty() && !l.starts_with('#'))
        .ok_or("私钥文件为空")?;
    let seed = b64d(line).map_err(|e| format!("私钥 base64 解码失败: {e}"))?;
    if seed.len() != 32 {
        return Err(format!("私钥种子长度非法({} != 32)", seed.len()));
    }
    Ok(seed)
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let err = (|| -> Result<(), String> {
        match args.get(1).map(|s| s.as_str()) {
            Some("--keygen") => {
                let out = args.get(2).ok_or("用法: ota-sign --keygen <私钥文件>")?;
                if std::path::Path::new(out).exists() {
                    return Err(format!("拒绝覆盖已存在的私钥文件: {out}"));
                }
                let (seed, pk) = ota_canon::generate_keypair()?;
                let fp = ota_canon::pubkey_fingerprint(&pk);
                let body = format!(
                    "# EasySSH Android OTA 发布机 Ed25519 私钥（仅发布机持有，勿入库/勿进源码包）\n\
                     # 公钥指纹(前16): {fp}\n\
                     # 客户端内嵌公钥(base64): {}\n",
                    b64e(&pk)
                );
                std::fs::write(out, format!("{body}{}\n", b64e(&seed)))
                    .map_err(|e| format!("写入私钥文件失败: {e}"))?;
                println!("公钥指纹(前16): {fp}");
                println!("公钥(base64): {}", b64e(&pk));
                println!("公钥(hex): {}", pk.iter().map(|b| format!("{b:02x}")).collect::<String>());
                println!("私钥已写入: {out}");
                Ok(())
            }
            Some("sign") => {
                let manifest_path = args
                    .get(2)
                    .ok_or("用法: ota-sign sign <清单.json> <私钥文件> [--out 输出.json]")?;
                let key_path = args.get(3).ok_or("缺少私钥文件参数")?;
                let seed = read_seed(key_path)?;
                let raw = std::fs::read_to_string(manifest_path).map_err(|e| format!("读取清单失败: {e}"))?;
                let mut json: serde_json::Value =
                    serde_json::from_str(&raw).map_err(|e| format!("清单 JSON 解析失败: {e}"))?;
                let mut m: OtaManifest = serde_json::from_value(json.clone())
                    .map_err(|e| format!("清单字段解析失败: {e}"))?;
                m.validate()?;
                // 签名前清空旧签名（幂等重签）
                m.signature.clear();
                let sig = ota_canon::sign_manifest(&m, &seed)?;
                json.as_object_mut()
                    .ok_or("清单根必须是 JSON 对象")?
                    .insert(OTA_SIG_FIELD.to_string(), serde_json::Value::String(sig.clone()));
                let pretty = serde_json::to_string_pretty(&json).map_err(|e| e.to_string())?;
                if let Some(i) = args.iter().position(|a| a == "--out") {
                    let out = args.get(i + 1).ok_or("--out 需要输出文件路径")?;
                    std::fs::write(out, format!("{pretty}\n"))
                        .map_err(|e| format!("写入输出失败: {e}"))?;
                    eprintln!("已签名清单写入: {out}");
                } else {
                    let mut so = std::io::stdout();
                    let _ = so.write_all(pretty.as_bytes());
                    let _ = so.write_all(b"\n");
                }
                Ok(())
            }
            Some("verify") => {
                let manifest_path = args.get(2).ok_or("用法: ota-sign verify <清单.json> <公钥base64>")?;
                let pk_b64 = args.get(3).ok_or("缺少公钥(base64) 参数")?;
                let raw = std::fs::read_to_string(manifest_path).map_err(|e| format!("读取清单失败: {e}"))?;
                let m: OtaManifest =
                    serde_json::from_str(&raw).map_err(|e| format!("清单 JSON 解析失败: {e}"))?;
                m.validate()?;
                let pk = b64d(pk_b64.trim()).map_err(|e| format!("公钥 base64 非法: {e}"))?;
                m.verify(&pk)?;
                println!(
                    "验签通过: version={} versionCode={} sha256={} 指纹={}",
                    m.version,
                    m.version_code,
                    m.sha256,
                    ota_canon::pubkey_fingerprint(&pk)
                );
                Ok(())
            }
            _ => Err(
                "用法:\n  ota-sign --keygen <私钥文件>\n  ota-sign sign <清单.json> <私钥文件> [--out 输出.json]\n  ota-sign verify <清单.json> <公钥base64>"
                    .into(),
            ),
        }
    })();
    if let Err(e) = err {
        eprintln!("错误: {e}");
        std::process::exit(1);
    }
}
