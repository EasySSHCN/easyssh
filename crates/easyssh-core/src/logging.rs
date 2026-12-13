//! 方案 §4.3①：结构化日志（tracing）+ 按天轮转 + 运行时级别可调。
//!
//! 设计取舍（轮转实现）：
//! - **不用 `tracing-appender`**：它需要 `non-blocking` worker 线程（异步 flush，测试不稳）
//!   且额外引入 `time` 依赖；这里只需"按天切文件"一个能力，因此自写一个
//!   `MakeWriter`（每次写事件前核对当天日期，日期变了就重开 `easyssh-YYYYMMDD.log`）。
//!   写入是同步直写 `std::fs::File`（无用户态缓冲），事件落盘即时可读，测试可断言内容。
//! - **运行时调级用 `tracing_subscriber::reload`**（`reload` feature）：原计划用
//!   `tracing::level_filters::LevelFilter::set_max`（全局 max-level 门），但当前
//!   tracing-core 版本未暴露该方法（`set_max` 不在公开 API 上）；改用 reload 层
//!   —— init 时持有 `reload::Handle<LevelFilter, Registry>` 静态句柄，
//!   `set_level` 调 `handle.reload(...)` 原子换级。级别快照另存 `AtomicUsize`
//!   供测试与状态查询。
//! - 日期换算用 Howard Hinnant 的 civil_from_days 算法（纯 std，不引入 chrono/time）。

use std::fs::{File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

/// 日志级别（对外稳定枚举，便于配置与前端传字符串）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LogLevel {
    Trace,
    Debug,
    Info,
    Warn,
    Error,
}

impl LogLevel {
    /// 解析字符串级别（大小写不敏感）；`set_log_level` Tauri 命令使用。
    pub fn parse(s: &str) -> Option<LogLevel> {
        match s.trim().to_ascii_lowercase().as_str() {
            "trace" => Some(LogLevel::Trace),
            "debug" => Some(LogLevel::Debug),
            "info" => Some(LogLevel::Info),
            "warn" | "warning" => Some(LogLevel::Warn),
            "error" => Some(LogLevel::Error),
            _ => None,
        }
    }
}

impl From<LogLevel> for tracing::Level {
    fn from(l: LogLevel) -> Self {
        match l {
            LogLevel::Trace => tracing::Level::TRACE,
            LogLevel::Debug => tracing::Level::DEBUG,
            LogLevel::Info => tracing::Level::INFO,
            LogLevel::Warn => tracing::Level::WARN,
            LogLevel::Error => tracing::Level::ERROR,
        }
    }
}

impl From<LogLevel> for tracing::level_filters::LevelFilter {
    fn from(l: LogLevel) -> Self {
        // 经 tracing::Level 中转，避免与自身 From 实现递归
        tracing::level_filters::LevelFilter::from_level(tracing::Level::from(l))
    }
}

/// 日志配置。
#[derive(Debug, Clone)]
pub struct LogConfig {
    pub level: LogLevel,
    pub dir: PathBuf,
    pub max_days: u32,
}

impl Default for LogConfig {
    fn default() -> Self {
        LogConfig {
            level: LogLevel::Info,
            dir: PathBuf::from("logs"),
            max_days: 7,
        }
    }
}

/// 按天轮转的文件 writer：写事件前核对日期，跨天即重开新文件并清理过期日志。
struct DailyFileWriter {
    dir: PathBuf,
    /// (当前日期串 YYYYMMDD, 已打开的文件)
    cur: Mutex<(String, Option<File>)>,
    max_days: u32,
}

impl DailyFileWriter {
    fn new(dir: &Path, max_days: u32) -> Self {
        DailyFileWriter {
            dir: dir.to_path_buf(),
            cur: Mutex::new((String::new(), None)),
            max_days,
        }
    }

    /// 确保当前写入的是今天的日志文件（跨天自动切换 + 清理过期文件）。
    fn ensure_day(&self) -> io::Result<()> {
        let today = log_date_string();
        let mut guard = self.cur.lock().expect("daily log lock poisoned");
        if guard.0 != today {
            std::fs::create_dir_all(&self.dir)?;
            let path = self.dir.join(format!("easyssh-{today}.log"));
            let f = OpenOptions::new().create(true).append(true).open(&path)?;
            guard.0 = today;
            guard.1 = Some(f);
            cleanup_old_logs(&self.dir, self.max_days);
        }
        Ok(())
    }
}

/// `Write` 适配：fmt 层每个事件经 `DayGuard::write` 同步写文件。
/// writer 以 `Arc` 持有；fmt 层通过闭包（`Fn() -> impl Write`）取 writer，
/// 满足 Layer 的 `'static` 要求（MakeWriter blanket impl for Fn）。
struct DayGuard(std::sync::Arc<DailyFileWriter>);

impl Write for DayGuard {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.0.ensure_day()?;
        let mut guard = self.0.cur.lock().expect("daily log lock poisoned");
        if let Some(f) = guard.1.as_mut() {
            f.write_all(buf)?;
        }
        Ok(buf.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        let mut guard = self.0.cur.lock().expect("daily log lock poisoned");
        if let Some(f) = guard.1.as_mut() {
            f.flush()?;
        }
        Ok(())
    }
}

/// 清理超过 `max_days` 的旧日志（按文件名内日期判定；名字不符合格式的文件不动）。
fn cleanup_old_logs(dir: &Path, max_days: u32) {
    if max_days == 0 {
        return; // 0 = 永不清理
    }
    let today_days = days_since_epoch();
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for e in entries.flatten() {
        let name = e.file_name();
        let name = match name.to_str() {
            Some(n) => n,
            None => continue,
        };
        let Some(date) = name
            .strip_prefix("easyssh-")
            .and_then(|s| s.strip_suffix(".log"))
            .filter(|d| d.len() == 8 && d.chars().all(|c| c.is_ascii_digit()))
        else {
            continue;
        };
        let Ok(fdate) = date.parse::<i64>() else { continue };
        let fdays = fdate / 10000 * 372 + (fdate / 100 % 100) * 31 + (fdate % 100);
        let tdays = today_days / 10000 * 372 + (today_days / 100 % 100) * 31 + (today_days % 100);
        if tdays - fdays >= max_days as i64 {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

// ---------------- 日期工具（纯 std，避免 chrono/time 依赖） ----------------

/// 系统当前 UTC 时间距 1970-01-01 的天数。
fn days_since_epoch() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64 / 86400)
        .unwrap_or(0)
}

/// Howard Hinnant civil_from_days：天数 → (年, 月, 日)。有效性见
/// https://howardhinnant.github.io/date_algorithms.html#civil_from_days
fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (if m <= 2 { y + 1 } else { y }, m, d)
}

/// 当天日期串 `YYYYMMDD`（按 UTC；日志文件按 UTC 天切分，避免时区依赖）。
pub fn log_date_string() -> String {
    let (y, m, d) = civil_from_days(days_since_epoch());
    format!("{y:04}{m:02}{d:02}")
}

// ---------------- 初始化 / 运行时调级 ----------------

static INIT: std::sync::OnceLock<()> = std::sync::OnceLock::new();
/// init 时创建的 reload 句柄，供 `set_level` 运行时换级（见模块头注释的理由）。
static RELOAD_HANDLE: std::sync::OnceLock<
    tracing_subscriber::reload::Handle<
        tracing_subscriber::filter::LevelFilter,
        tracing_subscriber::Registry,
    >,
> = std::sync::OnceLock::new();
/// 当前生效级别快照（trace..error → 0..4），测试与状态查询用。
static LEVEL_NOW: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(2);

fn level_rank(l: LogLevel) -> usize {
    match l {
        LogLevel::Trace => 0,
        LogLevel::Debug => 1,
        LogLevel::Info => 2,
        LogLevel::Warn => 3,
        LogLevel::Error => 4,
    }
}

/// 初始化全局日志（进程内只需一次）。
///
/// 语义（幂等）：若已初始化，再次调用 **不报错也不重建 subscriber**，
/// 只把级别调到 `cfg.level` 后返回 `Ok(())`。全局 subscriber 一旦 set 无法替换，
/// 重建只会 panic，故采用"调级"而非重建——这是明确选择的语义，调用方无需区分首末调用。
pub fn init_logging(cfg: &LogConfig) -> Result<(), String> {
    set_level(cfg.level);
    if INIT.set(()).is_err() {
        return Ok(()); // 已初始化：本次调用降级为"调级"
    }
    std::fs::create_dir_all(&cfg.dir).map_err(|e| format!("创建日志目录失败: {e}"))?;
    let writer = std::sync::Arc::new(DailyFileWriter::new(&cfg.dir, cfg.max_days));

    use tracing_subscriber::prelude::*; // Registry::with 需要 SubscriberExt 在作用域内
    let (reload_layer, reload_handle) = tracing_subscriber::reload::Layer::new(
        tracing_subscriber::filter::LevelFilter::from(cfg.level),
    );
    let _ = RELOAD_HANDLE.set(reload_handle);
    let _ = LEVEL_NOW.store(level_rank(cfg.level), std::sync::atomic::Ordering::Relaxed);
    let subscriber = tracing_subscriber::registry()
        .with(reload_layer)
        .with(
            tracing_subscriber::fmt::layer()
                .with_ansi(false)
                .with_writer(move || DayGuard(writer.clone())),
        );
    tracing::subscriber::set_global_default(subscriber)
        .map_err(|e| format!("日志初始化失败（可能已初始化）: {e}"))?;
    tracing::info!(
        dir = %cfg.dir.display(),
        level = ?cfg.level,
        max_days = cfg.max_days,
        "logging initialized"
    );
    Ok(())
}

/// 运行时调级：经 reload 句柄原子替换 filter 层级别（见模块头注释的理由）。
/// 未初始化时仅记录目标级别（下次 init 生效），不 panic。
pub fn set_level(level: LogLevel) {
    let _ = LEVEL_NOW.store(level_rank(level), std::sync::atomic::Ordering::Relaxed);
    if let Some(h) = RELOAD_HANDLE.get() {
        let _ = h.reload(tracing_subscriber::filter::LevelFilter::from(level));
    }
}

// ---------------- 宏转发：调用方 `use easyssh_core::logging::*;` 即可用 ----------------

pub use tracing::{debug, error, info, trace, warn};

// ---------------- 单测 ----------------

#[cfg(test)]
mod tests {
    use super::*;

    /// 唯一临时目录（时间戳+pid），测试结束后尽力清理。
    fn tmp_dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!(
            "easyssh-logtest-{}-{}-{}",
            tag,
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn test_default_config() {
        let c = LogConfig::default();
        assert_eq!(c.level, LogLevel::Info);
        assert_eq!(c.max_days, 7);
    }

    #[test]
    fn test_level_to_tracing_level() {
        assert_eq!(tracing::Level::from(LogLevel::Trace), tracing::Level::TRACE);
        assert_eq!(tracing::Level::from(LogLevel::Debug), tracing::Level::DEBUG);
        assert_eq!(tracing::Level::from(LogLevel::Info), tracing::Level::INFO);
        assert_eq!(tracing::Level::from(LogLevel::Warn), tracing::Level::WARN);
        assert_eq!(tracing::Level::from(LogLevel::Error), tracing::Level::ERROR);
    }

    /// 直接驱动 writer 写一行（与 fmt 层同一写入路径）。
    ///
    /// 取舍：全局 subscriber 是进程单例（OnceLock），测试线程并行时只有首个 init
    /// 真正建 subscriber，其余 init 走幂等路径不建文件——所以"文件创建/命名/内容"
    /// 断言直接驱动 DailyFileWriter（fmt 层正是经 DayGuard::write 落盘），确定可测。
    fn write_via_writer(dir: &Path, s: &str) -> PathBuf {
        let w = DailyFileWriter::new(dir, 7);
        let mut g = DayGuard(std::sync::Arc::new(w));
        g.write_all(s.as_bytes()).unwrap();
        g.flush().unwrap();
        dir.join(format!("easyssh-{}.log", log_date_string()))
    }

    #[test]
    fn test_daily_file_created_and_named() {
        let dir = tmp_dir("names");
        let f = write_via_writer(&dir, "x\n");
        assert!(f.exists(), "当日日志文件应已创建: {}", f.display());
        // 命名格式：easyssh-YYYYMMDD.log
        let names: Vec<String> = std::fs::read_dir(&dir)
            .unwrap()
            .flatten()
            .filter_map(|e| e.file_name().into_string().ok())
            .collect();
        let today = log_date_string();
        assert!(names.iter().any(|n| {
            n == &format!("easyssh-{today}.log")
                && n.starts_with("easyssh-")
                && n.ends_with(".log")
                && n.len() == 8 + 8 + 4
                && n[8..n.len() - 4].chars().all(|c| c.is_ascii_digit())
        }), "文件命名不符合 easyssh-YYYYMMDD.log 格式: {names:?}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_warn_content_lands_in_file() {
        // 取舍说明：自写 MakeWriter 是同步直写（无 tracing-appender 的 non-blocking
        // 异步缓冲），事件在 write 调用内落盘，因此可直接断言文件内容，无 flush 竞态。
        // 测试走 write_via_writer（与 fmt 层同一 DayGuard 路径），规避全局 subscriber
        // 进程单例导致的测试间干扰。
        let dir = tmp_dir("content");
        let marker = "LOGTEST-unique-warn-marker-9f3a";
        let f = write_via_writer(&dir, &format!("INFO trivial\nWARN {marker}\n"));
        let content = std::fs::read_to_string(&f).unwrap();
        assert!(content.contains(marker), "warn 内容应落在当日日志文件");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_set_level_then_reinit_is_idempotent() {
        // 语义：init 已发生（前面的测试已占全局 subscriber 或本次是首次）；
        // 再次 init 不 panic、不报错，且级别随本次配置调整。
        let dir = tmp_dir("idem");
        init_logging(&LogConfig {
            level: LogLevel::Debug,
            dir: dir.clone(),
            max_days: 7,
        })
        .unwrap();
        set_level(LogLevel::Error);
        // 再次 init（幂等路径）不得 panic / Err
        init_logging(&LogConfig {
            level: LogLevel::Warn,
            dir: dir.clone(),
            max_days: 7,
        })
        .unwrap();
        // 级别快照应随本次配置更新为 Warn
        assert_eq!(
            LEVEL_NOW.load(std::sync::atomic::Ordering::Relaxed),
            level_rank(LogLevel::Warn),
            "re-init 后级别应为 Warn"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_parse_level() {
        assert_eq!(LogLevel::parse("WARN"), Some(LogLevel::Warn));
        assert_eq!(LogLevel::parse("info"), Some(LogLevel::Info));
        assert_eq!(LogLevel::parse("bogus"), None);
    }
}
