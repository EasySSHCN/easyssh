//! 会话录制与回放（asciinema cast v2 格式）——纯库层，不做 UI、不碰网络。
//!
//! 格式（asciinema v2，逐行 JSON）：
//! - 首行 header：`{"version": 2, "width": W, "height": H, "timestamp": <unix秒>, "env": {"SHELL": "...", "TERM": "xterm-256color"}}`
//! - 后续每行事件：`[<f64秒>, "o", "<输出>"]` / `[<秒>, "i", "<输入>"]` / `[<秒>, "r", "<w>x<h>"]`
//! - 事件时间戳相对**首个事件**（首事件为 0.0），非负且单调不减。
//!
//! 隐私红线：`record_input` 默认启用保守过滤器——含 `\x00` 或长度 >4096 的输入
//! 记为 `[FILTERED]`。调用方可在接入 UI 时注入真正的密码过滤器
//! （`SessionRecorder::set_filter`，`FilterFn` 返回 `Some(替换文本)` 即替换）。

use std::io::Write as _;
use std::path::Path;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

/// 输入过滤器：返回 `Some(替换文本)` 表示记录替换文本，`None` 表示原样保留。
/// 默认实现把含 `\x00` 或长度 >4096 的输入替换为 `[FILTERED]`。
pub type FilterFn = Box<dyn Fn(&str) -> Option<String>>;

const FILTERED: &str = "[FILTERED]";

/// cast 事件种类。
#[derive(Debug, Clone, PartialEq, Serialize)]
pub enum CastEventData {
    /// 终端输出（`"o"`）。
    Output(String),
    /// 用户输入（`"i"`）。
    Input(String),
    /// 终端尺寸调整（`"r"`，格式 `<w>x<h>`）。
    Resize { width: u32, height: u32 },
}

impl<'de> Deserialize<'de> for CastEventData {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        // cast 行是 [time, "kind", payload]；这里只反序列化 kind+payload 两元组。
        let (kind, rest) = <(String, serde_json::Value) as Deserialize>::deserialize(d)?;
        match kind.as_str() {
            "o" => {
                let s = serde_json::from_value::<String>(rest)
                    .map_err(serde::de::Error::custom)?;
                Ok(CastEventData::Output(s))
            }
            "i" => {
                let s = serde_json::from_value::<String>(rest)
                    .map_err(serde::de::Error::custom)?;
                Ok(CastEventData::Input(s))
            }
            "r" => {
                let s = serde_json::from_value::<String>(rest)
                    .map_err(serde::de::Error::custom)?;
                let (w, h) = s.split_once('x').ok_or_else(|| {
                    serde::de::Error::custom(format!("r payload not WxH: {s}"))
                })?;
                let width = w.parse::<u32>().map_err(serde::de::Error::custom)?;
                let height = h.parse::<u32>().map_err(serde::de::Error::custom)?;
                Ok(CastEventData::Resize { width, height })
            }
            other => Err(serde::de::Error::custom(format!(
                "unknown event kind {other:?}"
            ))),
        }
    }
}

/// 单条事件：相对首事件的时间（秒，>=0.0）。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CastEvent {
    /// 相对首个事件的时间，秒。
    pub time: f64,
    #[serde(flatten)]
    pub data: CastEventData,
}

/// cast 文件头。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CastHeader {
    /// 固定为 2（asciinema v2）。
    pub version: u32,
    pub width: u32,
    pub height: u32,
    /// 文件创建时刻，unix 秒。
    pub timestamp: u64,
    pub env: CastEnv,
}

/// 环境信息。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CastEnv {
    /// SHELL，取不到时为 `/bin/sh` 占位。
    #[serde(rename = "SHELL")]
    pub shell: String,
    /// TERM，固定 `xterm-256color`。
    #[serde(rename = "TERM")]
    pub term: String,
}

/// 解析后的 cast 文件。
#[derive(Debug, Clone, PartialEq)]
pub struct CastFile {
    pub header: CastHeader,
    pub events: Vec<CastEvent>,
}

/// cast 解析错误。
#[derive(Debug, Clone, PartialEq, thiserror::Error)]
pub enum CastError {
    /// 首行不是合法 header 或 `version != 2`。
    #[error("bad cast header: {0}")]
    BadHeader(String),
    /// 第 `0`-based `idx` 行不是合法事件。
    #[error("bad cast event at line {0}: {1}")]
    BadEvent(usize, String),
    /// 第 `0`-based `idx` 个事件时间戳小于前一个（违反单调不减）。
    #[error("non-monotonic timestamps at event {0}")]
    NonMonotonic(usize),
    /// 文件为空（没有 header）。
    #[error("empty cast file")]
    Empty,
}

fn default_shell() -> String {
    std::env::var("SHELL").unwrap_or_else(|_| "/bin/sh".to_string())
}

/// 默认输入过滤器：含 `\x00` 或长度 >4096 ⇒ `[FILTERED]`。
fn default_filter(s: &str) -> Option<String> {
    if s.contains('\x00') || s.len() > 4096 {
        Some(FILTERED.to_string())
    } else {
        None
    }
}

/// 会话录制器。时间以 `std::time::Instant` 为源（可测性，不依赖外部时钟）。
pub struct SessionRecorder {
    width: u32,
    height: u32,
    created: SystemTime,
    start: Option<Instant>,
    events: Vec<CastEvent>,
    filter: FilterFn,
}

impl SessionRecorder {
    /// 新建录制器（指定初始终端尺寸）。
    pub fn new(width: u32, height: u32) -> Self {
        Self {
            width,
            height,
            created: SystemTime::now(),
            start: None,
            events: Vec::new(),
            filter: Box::new(default_filter),
        }
    }

    /// 注入过滤器（例如接入 UI 后的密码过滤器）。
    /// 传 `None` 恢复默认过滤器。
    pub fn set_filter(&mut self, f: Option<FilterFn>) {
        self.filter = f.unwrap_or_else(|| Box::new(default_filter));
    }

    fn elapsed(&mut self) -> f64 {
        match self.start {
            Some(t) => t.elapsed().as_secs_f64(),
            None => {
                self.start = Some(Instant::now());
                0.0
            }
        }
    }

    /// 记录一段终端输出。
    pub fn record_output(&mut self, data: &str) {
        let t = self.elapsed();
        self.events.push(CastEvent {
            time: t,
            data: CastEventData::Output(data.to_string()),
        });
    }

    /// 记录一段用户输入（先过过滤器；密码类输入默认被替换为 `[FILTERED]`）。
    pub fn record_input(&mut self, data: &str) {
        let t = self.elapsed();
        let kept = (self.filter)(data).unwrap_or_else(|| data.to_string());
        self.events.push(CastEvent {
            time: t,
            data: CastEventData::Input(kept),
        });
    }

    /// 记录一次终端尺寸调整（同时更新 header 备用尺寸）。
    pub fn record_resize(&mut self, w: u32, h: u32) {
        let t = self.elapsed();
        self.width = w;
        self.height = h;
        self.events.push(CastEvent {
            time: t,
            data: CastEventData::Resize {
                width: w,
                height: h,
            },
        });
    }

    fn header(&self) -> CastHeader {
        CastHeader {
            version: 2,
            width: self.width,
            height: self.height,
            timestamp: self
                .created
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_secs())
                .unwrap_or(0),
            env: CastEnv {
                shell: default_shell(),
                term: "xterm-256color".to_string(),
            },
        }
    }

    /// 序列化为完整 cast 文本（首行 header + 每事件一行）。
    pub fn to_cast(&self) -> String {
        let mut out = String::new();
        out.push_str(&serde_json::to_string(&self.header()).unwrap_or_default());
        out.push('\n');
        for ev in &self.events {
            let line = match &ev.data {
                CastEventData::Output(s) => format!("[{:.6},\"o\",{}]", ev.time, json_str(s)),
                CastEventData::Input(s) => format!("[{:.6},\"i\",{}]", ev.time, json_str(s)),
                CastEventData::Resize { width, height } => {
                    format!("[{:.6},\"r\",\"{}x{}\"]", ev.time, width, height)
                }
            };
            out.push_str(&line);
            out.push('\n');
        }
        out
    }

    /// 写入 cast 文件并返回字节数。空录制（只有 header）同样合法。
    pub fn save(&self, path: &Path) -> std::io::Result<u64> {
        let text = self.to_cast();
        let mut f = std::fs::File::create(path)?;
        f.write_all(text.as_bytes())?;
        Ok(text.len() as u64)
    }
}

fn json_str(s: &str) -> String {
    serde_json::to_string(s).unwrap_or_else(|_| "\"\"".to_string())
}

/// 解析 cast 文本。校验：header 存在且 `version == 2`；事件行可解析；
/// 事件时间戳非负且单调不减（违反返回 `CastError::NonMonotonic(idx)`）。
pub fn parse_cast(text: &str) -> Result<CastFile, CastError> {
    let mut lines = text.lines().peekable();
    let header_line = lines.next().ok_or(CastError::Empty)?;
    let header: CastHeader = serde_json::from_str(header_line)
        .map_err(|e| CastError::BadHeader(format!("line 1 not valid JSON header: {e}")))?;
    if header.version != 2 {
        return Err(CastError::BadHeader(format!(
            "unsupported version {} (expected 2)",
            header.version
        )));
    }

    let mut events: Vec<CastEvent> = Vec::new();
    for (idx, line) in lines.enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        let raw: serde_json::Value = serde_json::from_str(line)
            .map_err(|e| CastError::BadEvent(idx, format!("not JSON: {e}")))?;
        let arr = raw.as_array().ok_or_else(|| {
            CastError::BadEvent(idx, format!("not an array: {line}"))
        })?;
        if arr.len() != 3 {
            return Err(CastError::BadEvent(
                idx,
                format!("expected [time, kind, data], got {line}"),
            ));
        }
        let time = arr[0]
            .as_f64()
            .ok_or_else(|| CastError::BadEvent(idx, format!("time not f64: {line}")))?;
        if !time.is_finite() || time < 0.0 {
            return Err(CastError::BadEvent(
                idx,
                format!("time must be finite and >= 0: {time}"),
            ));
        }
        let kind = arr[1]
            .as_str()
            .ok_or_else(|| CastError::BadEvent(idx, format!("kind not string: {line}")))?;
        let data = match kind {
            "o" => CastEventData::Output(
                arr[2]
                    .as_str()
                    .map(str::to_string)
                    .ok_or_else(|| CastError::BadEvent(idx, format!("o payload not string: {line}")))?,
            ),
            "i" => CastEventData::Input(
                arr[2]
                    .as_str()
                    .map(str::to_string)
                    .ok_or_else(|| CastError::BadEvent(idx, format!("i payload not string: {line}")))?,
            ),
            "r" => {
                let s = arr[2]
                    .as_str()
                    .ok_or_else(|| CastError::BadEvent(idx, format!("r payload not string: {line}")))?;
                let (w, h) = s
                    .split_once('x')
                    .ok_or_else(|| CastError::BadEvent(idx, format!("r payload not WxH: {line}")))?;
                let width = w.parse::<u32>().map_err(|e| {
                    CastError::BadEvent(idx, format!("r width invalid: {e}"))
                })?;
                let height = h.parse::<u32>().map_err(|e| {
                    CastError::BadEvent(idx, format!("r height invalid: {e}"))
                })?;
                CastEventData::Resize { width, height }
            }
            other => {
                return Err(CastError::BadEvent(
                    idx,
                    format!("unknown event kind {other:?}: {line}"),
                ))
            }
        };
        if let Some(prev) = events.last() {
            if time < prev.time {
                return Err(CastError::NonMonotonic(idx));
            }
        }
        events.push(CastEvent { time, data });
    }

    Ok(CastFile { header, events })
}

#[cfg(test)]
mod tests {
    use super::*;

    // ① 空录制器 to_cast 含合法 header
    #[test]
    fn empty_recorder_yields_valid_header() {
        let r = SessionRecorder::new(80, 24);
        let cast = r.to_cast();
        let parsed = parse_cast(&cast).expect("empty cast should parse");
        assert_eq!(parsed.header.version, 2);
        assert_eq!(parsed.header.width, 80);
        assert_eq!(parsed.header.height, 24);
        assert_eq!(parsed.header.env.term, "xterm-256color");
        assert!(parsed.events.is_empty());
    }

    // ② 记录输出后事件行正确（时间递增）
    #[test]
    fn output_events_are_increasing_time() {
        let mut r = SessionRecorder::new(120, 40);
        r.record_output("hello");
        r.record_output("world");
        let cast = r.to_cast();
        let lines: Vec<&str> = cast.lines().collect();
        assert_eq!(lines.len(), 3);
        assert!(lines[1].starts_with("[0.000000,\"o\",\"hello\"]"), "got {}", lines[1]);
        assert!(lines[2].contains("\"o\"") && lines[2].contains("world"));
        let parsed = parse_cast(&cast).expect("parse");
        assert_eq!(parsed.events.len(), 2);
        assert!(parsed.events[1].time >= parsed.events[0].time);
        match &parsed.events[0].data {
            CastEventData::Output(s) => assert_eq!(s, "hello"),
            _ => panic!("expected output event"),
        }
    }

    // ③ parse_cast 往返：record → save 内容 → parse 回来事件数一致
    #[test]
    fn roundtrip_preserves_events() {
        let mut r = SessionRecorder::new(100, 30);
        r.record_output("$ ");
        r.record_input("ls\r");
        r.record_output("a.txt\nb.txt\n");
        r.record_resize(110, 35);
        r.record_input("exit\r");
        let dir = std::env::temp_dir().join("easyssh-core-recording-test");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("rt.cast");
        let n = r.save(&path).expect("save");
        assert!(n > 0);
        let text = std::fs::read_to_string(&path).unwrap();
        let parsed = parse_cast(&text).expect("parse");
        assert_eq!(parsed.events.len(), 5);
        match &parsed.events[3].data {
            CastEventData::Resize { width, height } => {
                assert_eq!((*width, *height), (110, 35))
            }
            _ => panic!("expected resize"),
        }
        match &parsed.events[1].data {
            CastEventData::Input(s) => assert_eq!(s, "ls\r"),
            _ => panic!("expected input"),
        }
        let _ = std::fs::remove_file(&path);
    }

    // ④ 非单调时间被拒
    #[test]
    fn non_monotonic_rejected() {
        let text = "{\"version\":2,\"width\":80,\"height\":24,\"timestamp\":0,\"env\":{\"SHELL\":\"/bin/sh\",\"TERM\":\"xterm-256color\"}}\n\
                    [1.0,\"o\",\"a\"]\n[0.5,\"o\",\"b\"]\n";
        match parse_cast(text) {
            Err(CastError::NonMonotonic(idx)) => assert_eq!(idx, 1),
            other => panic!("expected NonMonotonic, got {:?}", other.map(|f| f.events.len())),
        }
    }

    // ⑤ 坏 header 被拒
    #[test]
    fn bad_header_rejected() {
        // 空
        assert_eq!(parse_cast(""), Err(CastError::Empty));
        // 非 JSON
        assert!(matches!(parse_cast("not json\n"), Err(CastError::BadHeader(_))));
        // version != 2
        let v1 = "{\"version\":1,\"width\":80,\"height\":24,\"timestamp\":0,\"env\":{\"SHELL\":\"/bin/sh\",\"TERM\":\"x\"}}\n";
        assert!(matches!(parse_cast(v1), Err(CastError::BadHeader(_))));
    }

    // ⑥ 默认过滤器把超长输入替换为 [FILTERED]
    #[test]
    fn default_filter_replaces_oversized_input() {
        let mut r = SessionRecorder::new(80, 24);
        let long = "x".repeat(4097);
        r.record_input(&long);
        r.record_input("short ok");
        r.record_input("has\0nul");
        let parsed = parse_cast(&r.to_cast()).expect("parse");
        match &parsed.events[0].data {
            CastEventData::Input(s) => assert_eq!(s, "[FILTERED]"),
            _ => panic!("expected input"),
        }
        match &parsed.events[1].data {
            CastEventData::Input(s) => assert_eq!(s, "short ok"),
            _ => panic!("expected input"),
        }
        match &parsed.events[2].data {
            CastEventData::Input(s) => assert_eq!(s, "[FILTERED]"),
            _ => panic!("expected input"),
        }
    }

    // 补充：自定义过滤器（密码过滤器注入点）
    #[test]
    fn custom_filter_can_mask_passwords() {
        let mut r = SessionRecorder::new(80, 24);
        r.set_filter(Some(Box::new(|s| {
            if s.contains("password") {
                Some("[REDACTED]".to_string())
            } else {
                None
            }
        })));
        r.record_input("password123");
        r.record_input("normal");
        let parsed = parse_cast(&r.to_cast()).expect("parse");
        match &parsed.events[0].data {
            CastEventData::Input(s) => assert_eq!(s, "[REDACTED]"),
            _ => panic!("expected input"),
        }
        match &parsed.events[1].data {
            CastEventData::Input(s) => assert_eq!(s, "normal"),
            _ => panic!("expected input"),
        }
    }
}
