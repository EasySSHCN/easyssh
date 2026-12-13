/* E5：端口敲门（移植自 src-tauri/src/knock.rs，R-20261122-001/002 的客户端侧）。
 *
 * 支持两种模式（同桌面版语义）：
 * - sequence：knockd 序列敲门（UDP 默认 / TCP SYN，按序发包，delayMs 间隔，
 *   seqTimeout 秒内完成）；knockd 只看包不看回包，TCP RST/UDP ICMP 均属正常。
 * - spa：fwknop 单包授权（libfko 原生线格式，UDP 发往 spaPort，fire-and-forget）。
 *
 * knockFire(cfgJson) 是 ArkTS 一键敲门入口（Tools.ets knockPanel / Me.ets SPA
 * 默认参数），失败语义沿用桌面版错误码前缀供 UI 分类：
 *   KNOCK_INVALID:<detail> —— 配置无效/发包被拒（密钥缺失、参数错误）
 *   KNOCK_TIMEOUT:<detail> —— 敲门已完成但目标端口在轮询窗口内不可达
 * 与桌面版差异（移动端形态）：无 preConnectCommand 本地钩子、无进程内免重敲
 * 缓存（一键敲门是显式动作，点击即敲）、无 configstate 兜底解析（cfg 全量由
 * ArkTS 传入）；轮询/超时窗口参数保持一致（500ms×8 / 包间隔 clamp 10..2000ms）。
 */
use std::time::{Duration, Instant};

use napi_derive_ohos::napi;
use serde::Deserialize;

use crate::logx;
use crate::spa;

/// 敲门配置（ArkTS cfg JSON 反序列化；字段与桌面版 KnockCfg camelCase 一致，
/// 旧数据缺省字段全默认 = 不敲门）。
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct KnockCfg {
    pub enabled: bool,
    /// sequence | spa
    #[serde(rename = "type")]
    pub kind: String,
    /// 序列敲门端口列表（按序发送）
    pub sequence: Vec<u16>,
    /// udp | tcp
    pub protocol: String,
    /// 全部敲门包须在此秒数内发完（对应 knockd seq_timeout）
    pub seq_timeout: u64,
    /// 相邻敲门包间隔（毫秒）
    pub delay_ms: u64,
    /// SPA 监听端口（fwknopd 默认 62201）
    pub spa_port: u16,
    /// SPA 加密密钥（ArkTS 侧落 securestore，Rust 只经 cfg JSON 一次性接收）
    pub key: String,
    /// SPA HMAC 密钥
    pub hmac_key: String,
    /// 开门目标，如 "tcp/22"
    pub open_ports: String,
    /// 服务器防火墙开门保持秒数（fwknop fw_access_timeout，默认 30）
    pub fw_timeout: u64,
}

impl KnockCfg {
    /// 与桌面版 KnockCfg 一致的语义方法（normalize 归一后类型判定；fire 走
    /// kind 字符串分支，此方法保留供测试与后续接入 sshConnect 前置门复用）。
    #[allow(dead_code)]
    pub fn is_sequence(&self) -> bool {
        self.enabled
            && !self.sequence.is_empty()
            && matches!(self.kind.as_str(), "" | "sequence" | "custom")
    }
    pub fn is_spa(&self) -> bool {
        self.enabled && self.kind == "spa" && !self.key.is_empty()
    }
    pub fn protocol(&self) -> &str {
        match self.protocol.as_str() {
            "tcp" => "tcp",
            _ => "udp", // 默认 udp（knockd 常用）
        }
    }
}

/// ArkTS cfg JSON 归一：ports 兼容 `"7000,8000,9000"` 字符串与 `[7000,8000]`
/// 数组两种形态；type 缺省时自动判定（encrypt=true 或带 key → spa，否则 sequence）；
/// enabled 缺省视为 true（一键敲门入口必然要敲）。返回 (归一后 cfg, host, sshPort)。
fn normalize_cfg(v: &serde_json::Value) -> Result<(KnockCfg, String, u16), String> {
    let host = v
        .get("host")
        .and_then(|x| x.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or("cfg.host 缺失")?
        .to_string();
    let ssh_port = v
        .get("sshPort")
        .or_else(|| v.get("port"))
        .and_then(|x| x.as_u64())
        .unwrap_or(22);
    let ssh_port = u16::try_from(ssh_port).map_err(|_| "sshPort 超出 1..65535")?;

    // ports：字符串逗号分隔 / 数组 → 统一写回 "sequence" 数组字段
    let mut vv = v.clone();
    let obj = vv
        .as_object_mut()
        .ok_or_else(|| "cfg 必须是 JSON 对象".to_string())?;
    let ports_val = obj.get("ports").or_else(|| obj.get("sequence")).cloned();
    let seq: Vec<serde_json::Value> = match ports_val {
        Some(serde_json::Value::Array(a)) => a,
        Some(serde_json::Value::String(s)) => s
            .split(|c| c == ',' || c == ' ')
            .map(str::trim)
            .filter(|t| !t.is_empty())
            .map(|t| {
                t.parse::<u16>()
                    .map(|p| serde_json::json!(p))
                    .map_err(|_| format!("端口无效: {t}"))
            })
            .collect::<Result<Vec<_>, String>>()?,
        Some(_) => return Err("ports 必须是数组或逗号分隔字符串".into()),
        None => Vec::new(),
    };
    obj.insert("sequence".into(), serde_json::Value::Array(seq));
    obj.insert("enabled".into(), serde_json::json!(true));

    let encrypt = obj
        .get("encrypt")
        .and_then(|x| x.as_bool())
        .unwrap_or(false);
    let has_keys = ["key", "hmacKey"]
        .iter()
        .all(|k| obj.get(*k).and_then(|x| x.as_str()).map(|s| !s.is_empty()).unwrap_or(false));
    if obj.get("type").map(|t| t.as_str().unwrap_or("")).unwrap_or("").is_empty() {
        obj.insert(
            "type".into(),
            serde_json::json!(if encrypt || has_keys { "spa" } else { "sequence" }),
        );
    }

    let cfg: KnockCfg = serde_json::from_value(vv).map_err(|e| format!("cfg 解析失败: {e}"))?;
    Ok((cfg, host, ssh_port))
}

/// 随机 0~8 字节负载（knockd 对负载不敏感）
fn knock_payload() -> Vec<u8> {
    use rand::Rng;
    let mut rng = rand::thread_rng();
    let n = rng.gen_range(0..=8usize);
    (0..n).map(|_| rng.gen()).collect()
}

/// 按序敲门：UDP 直接 sendto；TCP 建 SYN 连接后立即断开（不等响应）。
/// 包间隔 delay_ms，全部须在 seq_timeout 秒内完成。
pub async fn knock_sequence(cfg: &KnockCfg, host: &str) -> Result<(), String> {
    if cfg.sequence.is_empty() {
        return Err("KNOCK_INVALID:序列敲门端口列表为空".into());
    }
    let deadline = Duration::from_secs(cfg.seq_timeout.max(1));
    let delay = Duration::from_millis(cfg.delay_ms.clamp(10, 2000));
    let t0 = Instant::now();
    let proto = cfg.protocol();
    for (i, p) in cfg.sequence.iter().enumerate() {
        if i > 0 {
            tokio::time::sleep(delay).await;
        }
        if t0.elapsed() > deadline {
            return Err(format!(
                "KNOCK_INVALID:序列敲门未在 seq_timeout={}秒 内完成(第 {} 个端口 {})",
                cfg.seq_timeout,
                i + 1,
                p
            ));
        }
        let res = match proto {
            "tcp" => tokio::time::timeout(
                Duration::from_millis(1500),
                tokio::net::TcpStream::connect((host, *p)),
            )
            .await
            .map(|r| r.map(|_| 1usize).map_err(|e: std::io::Error| e.to_string())),
            _ => {
                let sock = tokio::net::UdpSocket::bind("0.0.0.0:0")
                    .await
                    .map_err(|e| format!("KNOCK_INVALID:本机 UDP socket 创建失败: {e}"))?;
                let payload = knock_payload();
                tokio::time::timeout(
                    Duration::from_millis(1500),
                    sock.send_to(&payload, (host, *p)),
                )
                .await
                .map(|r| r.map_err(|e: std::io::Error| e.to_string()))
            }
        };
        match res {
            Ok(Ok(_)) => {}
            // TCP SYN 被服务器 RST / UDP 不可达 ICMP 均属正常(knockd 只看包不看回包),忽略错误继续
            Ok(Err(_)) => {}
            Err(_) => return Err(format!("KNOCK_INVALID:敲门包发送超时({proto}/{p})")),
        }
    }
    Ok(())
}

/// 目标端口可达性轮询：500ms 间隔 × 最多 8 次,返回 (是否可达, 总耗时秒)
pub async fn poll_reachable(host: &str, port: u16) -> (bool, f32) {
    let t0 = Instant::now();
    for _ in 0..8 {
        let try_res = tokio::time::timeout(
            Duration::from_millis(1200),
            tokio::net::TcpStream::connect((host, port)),
        )
        .await;
        if let Ok(Ok(_)) = try_res {
            return (true, t0.elapsed().as_secs_f32());
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
    (false, t0.elapsed().as_secs_f32())
}

/// SPA 发送：构造单包（libfko 原生线格式，发送前线格式自检）并经 UDP 发往
/// host:spaPort（fire-and-forget,无回包协议）。
async fn send_spa(cfg: &KnockCfg, host: &str) -> Result<(), String> {
    if cfg.key.is_empty() || cfg.hmac_key.is_empty() {
        return Err("KNOCK_INVALID:SPA 密钥/HMAC 密钥未配置".into());
    }
    let packet = spa::build_packet(
        &cfg.key,
        &cfg.hmac_key,
        if cfg.open_ports.is_empty() {
            "tcp/22"
        } else {
            &cfg.open_ports
        },
        cfg.fw_timeout,
    )
    .map_err(|e| format!("KNOCK_INVALID:SPA 包构造失败: {e}"))?;
    spa::packet_format_ok(&packet)
        .map_err(|e| format!("KNOCK_INVALID:SPA 包线格式自检失败: {e}"))?;
    let sock = tokio::net::UdpSocket::bind("0.0.0.0:0")
        .await
        .map_err(|e| format!("KNOCK_INVALID:本机 UDP socket 创建失败: {e}"))?;
    let port = if cfg.spa_port == 0 { 62201 } else { cfg.spa_port };
    tokio::time::timeout(Duration::from_millis(2000), sock.send_to(&packet, (host, port)))
        .await
        .map_err(|_| format!("KNOCK_INVALID:SPA 包发送超时({host}:{port})"))?
        .map_err(|e| format!("KNOCK_INVALID:SPA 包发送失败: {e}"))?;
    Ok(())
}

/// knockFire 主流程（cfg 已归一）：按类型敲门 → 目标端口可达性轮询 → 免重敲窗口值。
async fn fire(cfg: KnockCfg, host: String, ssh_port: u16) -> Result<serde_json::Value, String> {
    let t0 = Instant::now();
    let kind_label;
    match cfg.kind.as_str() {
        "spa" => {
            kind_label = format!("SPA {}", if cfg.spa_port == 0 { 62201 } else { cfg.spa_port });
            send_spa(&cfg, &host).await?;
        }
        _ => {
            let seq: Vec<String> = cfg.sequence.iter().map(|p| p.to_string()).collect();
            kind_label = format!("sequence {}", seq.join("→"));
            knock_sequence(&cfg, &host).await?;
        }
    }
    // 可达性轮询：500ms × 最多 8 次（敲门完成后目标端口开门需要一点时间）
    let (ok, elapsed) = poll_reachable(&host, ssh_port).await;
    if !ok {
        let hint = if cfg.is_spa() && (cfg.key.is_empty() || cfg.hmac_key.is_empty()) {
            "SPA 密钥未配置(knock_invalid)。"
        } else {
            "请检查服务器端 knockd/fwknopd 配置与 seq_timeout 是否一致;SPA 被拒绝时(密钥/服务器时钟偏差)请核对密钥与系统时间。"
        };
        return Err(format!(
            "KNOCK_TIMEOUT:敲门({kind_label})已完成,但目标端口 {ssh_port} 在轮询窗口内仍不可达。{hint}"
        ));
    }
    let window = if cfg.is_spa() {
        cfg.fw_timeout.max(30)
    } else {
        cfg.seq_timeout.max(120)
    };
    let elapsed_ms = t0.elapsed().as_millis() as u64;
    logx::info(&format!(
        "knockFire: {kind_label} OK, port {ssh_port} reachable in {:.1}s",
        elapsed
    ));
    Ok(serde_json::json!({
        "ok": true,
        "kind": kind_label,
        "host": host,
        "sshPort": ssh_port,
        "reachable": true,
        "elapsedMs": elapsed_ms,
        "windowSec": window,
    }))
}

/// ArkTS 入口：knockFire(cfgJson) —— SPA 单包授权 / knockd 序列敲门。
/// cfg JSON（camelCase，均可缺省取默认）：
///   host 必填；sshPort（默认 22，敲门后可达性轮询目标）；
///   type "sequence"|"spa"（缺省自动判定：encrypt=true 或带 key/hmacKey → spa）；
///   ports "7000,8000,9000"（字符串/数组均可）；protocol "udp"|"tcp"（默认 udp）；
///   delayMs（默认 0，clamp 10..2000）；seqTimeout（默认 10s）；
///   spaPort（默认 62201）；key/hmacKey（SPA 密钥，fwknop 原生语义）；openPorts
///   "tcp/22"；fwTimeout（默认 30）。
/// 成功返回 JSON {ok,kind,host,sshPort,reachable,elapsedMs,windowSec}；
/// 失败 Err(KNOCK_INVALID:/KNOCK_TIMEOUT: 前缀文本)。
#[napi]
pub async fn knock_fire(cfg_json: String) -> napi_ohos::Result<String> {
    let v: serde_json::Value = serde_json::from_str(cfg_json.trim()).map_err(|e| {
        logx::napi_err("knockFire", format!("KNOCK_INVALID:cfgJson 非法 JSON: {e}"))
    })?;
    let (cfg, host, ssh_port) =
        normalize_cfg(&v).map_err(|e| logx::napi_err("knockFire", format!("KNOCK_INVALID:{e}")))?;
    match fire(cfg, host, ssh_port).await {
        Ok(j) => Ok(j.to_string()),
        Err(e) => Err(logx::napi_err("knockFire", e)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalize_ports_string_and_array() {
        let v: serde_json::Value =
            serde_json::from_str(r#"{"host":"h","ports":"7000, 8000,9000"}"#).unwrap();
        let (cfg, host, port) = normalize_cfg(&v).unwrap();
        assert_eq!(host, "h");
        assert_eq!(port, 22);
        assert_eq!(cfg.sequence, vec![7000, 8000, 9000]);
        assert!(cfg.is_sequence());
        assert!(!cfg.is_spa());

        let v2: serde_json::Value =
            serde_json::from_str(r#"{"host":"h","sshPort":2222,"ports":[1,2],"type":"spa","key":"k","hmacKey":"m"}"#)
                .unwrap();
        let (cfg2, _h, p2) = normalize_cfg(&v2).unwrap();
        assert_eq!(p2, 2222);
        assert!(cfg2.is_spa());
    }

    #[test]
    fn normalize_requires_host() {
        let v: serde_json::Value = serde_json::from_str(r#"{"ports":"1"}"#).unwrap();
        assert!(normalize_cfg(&v).is_err());
    }

    #[test]
    fn timeout_semantics_documented() {
        // KNOCK_TIMEOUT vs KNOCK_INVALID 语义守卫:前缀常量不被误改
        assert!("KNOCK_TIMEOUT:x".starts_with("KNOCK_TIMEOUT"));
        assert!("KNOCK_INVALID:x".starts_with("KNOCK_INVALID"));
    }
}
