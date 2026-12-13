//! SFTP 流式传输循环（双端共享）：`.part` 断点续传 + 进度 + 取消。
//!
//! 调用方（easyssh-ohos / easyssh-android）负责绑定层差异部分：
//! 打开 SFTP channel、读远端大小、注册取消旗标、把 [`Progress`] 适配成 TSFN / callback interface；
//! 本模块负责与绑定层无关的读写循环、偏移续传、上限与取消检查、原子改名收尾。
//!
//! 设计要点：
//! - 64KB 分块，进度每 512KB 一报（跨语言回调不宜过密）；
//! - 下载先写 `<local>.part`，完成后 `rename` 落目标（中断即天然可续）；
//! - 上传按远端已有长度 seek 续写（远端 <= 本地大小才续，否则重写）；
//! - 单文件防御上限默认 8GiB（流式，无内存放大）；
//! - 取消：`AtomicBool` 置位 → 下个 chunk 退出并返回 [`CANCELED`] 前缀错误，半成品保留。

use std::io::{Read as _, Seek as _, Write as _};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use russh_sftp::client::SftpSession;
use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt};

/// 下载半成品后缀（存在即视为可续传）
pub const PART_SUFFIX: &str = ".part";
/// 单文件防御上限（流式传输，不做整文件缓冲）
pub const MAX_FILE_BYTES: u64 = 8 * 1024 * 1024 * 1024;
/// 分块大小（与双端历史实现一致）
pub const CHUNK: usize = 64 * 1024;
/// 进度回调最小字节间隔
pub const PROGRESS_STEP: u64 = 512 * 1024;
/// 取消错误前缀（UI 据此判定「用户暂停」而非失败）
pub const CANCELED: &str = "TRANSFER_CANCELED";

/// 进度回调（双端各自适配：NAPI TSFN `"p:<got>:<total>"` / UniFFI callback interface）
pub type Progress<'a> = &'a (dyn Fn(u64, u64) + Send + Sync);

/// 传输结果
#[derive(Debug, Clone)]
pub struct XferResult {
    /// 本次写入字节（续传时为增量）
    pub bytes: u64,
    /// 文件总大小
    pub total: u64,
    /// 续传起点（0=全新传输）
    pub resumed_from: u64,
    /// 落地路径（下载=本地；上传=远端）
    pub path: String,
}

/// 单次传输参数
pub struct XferOpts<'a> {
    /// 半成品路径（下载=本地 .part；上传不使用）
    pub part_path: String,
    /// 最终路径（下载=本地目标；上传=远端目标）
    pub final_path: String,
    /// 续传起点（下载=part 长度；上传=远端已有长度）
    pub offset: u64,
    /// 文件总大小（0=未知）
    pub total: u64,
    /// 大小上限
    pub limit: u64,
    /// 取消旗标
    pub cancel: &'a AtomicBool,
    /// 单次 IO 超时
    pub io_timeout: Duration,
}

/// 远端文件大小（stat 失败返回 None：大小未知不阻断传输，进度退化为不确定）
pub async fn remote_size(sftp: &SftpSession, path: &str, stage_timeout: Duration) -> Option<u64> {
    match tokio::time::timeout(stage_timeout, sftp.metadata(path)).await {
        Ok(Ok(md)) => md.size,
        _ => None,
    }
}

/// 计算下载续传起点：`.part` 存在且不超过总大小则取其长度，否则 0。
pub fn resume_offset(part_path: &str, total: u64, resume: bool) -> u64 {
    if !resume {
        // 不续传：清掉旧半成品，从头开始
        let _ = std::fs::remove_file(part_path);
        return 0;
    }
    match std::fs::metadata(part_path) {
        Ok(md) => {
            if total > 0 {
                md.len().min(total)
            } else {
                md.len()
            }
        }
        Err(_) => 0,
    }
}

/// 流式下载：`remote` → `opts.part_path`（完成后 rename 到 `opts.final_path`）。
///
/// `open_timeout` 用于 open/seek 阶段。返回增量字节与总大小。
pub async fn download(
    sftp: &SftpSession,
    remote: &str,
    opts: XferOpts<'_>,
    open_timeout: Duration,
    progress: Progress<'_>,
) -> Result<XferResult, String> {
    let mut file = tokio::time::timeout(open_timeout, sftp.open(remote))
        .await
        .map_err(|_| format!("sftp: open {remote} 超时"))?
        .map_err(|e| format!("sftp: open {remote}: {e}"))?;
    if opts.offset > 0 {
        tokio::time::timeout(
            opts.io_timeout,
            file.seek(std::io::SeekFrom::Start(opts.offset)),
        )
        .await
        .map_err(|_| format!("sftp: seek {remote} 超时"))?
        .map_err(|e| format!("sftp: seek {remote}: {e}"))?;
    }
    let mut local = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&opts.part_path)
        .map_err(|e| format!("sftp: 打开临时文件 {} 失败: {e}", opts.part_path))?;
    progress(opts.offset, opts.total);
    let mut chunk = vec![0u8; CHUNK];
    let mut written: u64 = 0;
    let mut last_report: u64 = 0;
    loop {
        if opts.cancel.load(Ordering::SeqCst) {
            let _ = local.flush();
            return Err(format!(
                "{CANCELED}: {remote} 已在 {}{}B 处暂停（.part 可续传）",
                opts.offset, written
            ));
        }
        let n = tokio::time::timeout(opts.io_timeout, file.read(&mut chunk))
            .await
            .map_err(|_| format!("sftp: read {remote} 超时"))?
            .map_err(|e| format!("sftp: read: {e}"))?;
        if n == 0 {
            break;
        }
        if opts.offset + written + n as u64 > opts.limit {
            return Err(format!("sftp: {remote} 超过上限 {}B", opts.limit));
        }
        local
            .write_all(&chunk[..n])
            .map_err(|e| format!("sftp: 写 {} 失败: {e}", opts.part_path))?;
        written += n as u64;
        if written - last_report >= PROGRESS_STEP {
            last_report = written;
            progress(opts.offset + written, opts.total);
        }
    }
    local
        .flush()
        .map_err(|e| format!("sftp: flush {} 失败: {e}", opts.part_path))?;
    drop(local);
    std::fs::rename(&opts.part_path, &opts.final_path).map_err(|e| {
        format!(
            "sftp: 改名 {} → {} 失败: {e}",
            opts.part_path, opts.final_path
        )
    })?;
    let done_total = opts.total.max(opts.offset + written);
    progress(done_total, done_total);
    Ok(XferResult {
        bytes: written,
        total: done_total,
        resumed_from: opts.offset,
        path: opts.final_path,
    })
}

/// 流式上传：本地 `local_path` → 远端 `remote`（按 `opts.offset` seek 续写）。
pub async fn upload(
    sftp: &SftpSession,
    remote: &str,
    local_path: &str,
    opts: XferOpts<'_>,
    open_timeout: Duration,
    progress: Progress<'_>,
) -> Result<XferResult, String> {
    use russh_sftp::protocol::OpenFlags;
    let flags = if opts.offset > 0 {
        OpenFlags::CREATE | OpenFlags::WRITE
    } else {
        OpenFlags::CREATE | OpenFlags::WRITE | OpenFlags::TRUNCATE
    };
    let mut file = tokio::time::timeout(open_timeout, sftp.open_with_flags(remote, flags))
        .await
        .map_err(|_| format!("sftp: open {remote} 超时"))?
        .map_err(|e| format!("sftp: open {remote}: {e}"))?;
    if opts.offset > 0 {
        tokio::time::timeout(
            opts.io_timeout,
            file.seek(std::io::SeekFrom::Start(opts.offset)),
        )
        .await
        .map_err(|_| format!("sftp: seek {remote} 超时"))?
        .map_err(|e| format!("sftp: seek {remote}: {e}"))?;
    }
    let mut local = std::fs::File::open(local_path)
        .map_err(|e| format!("sftp: 读本地 {local_path} 失败: {e}"))?;
    if opts.offset > 0 {
        local
            .seek(std::io::SeekFrom::Start(opts.offset))
            .map_err(|e| format!("sftp: seek 本地 {local_path} 失败: {e}"))?;
    }
    progress(opts.offset, opts.total);
    let mut buf = vec![0u8; CHUNK];
    let mut written: u64 = 0;
    let mut last_report: u64 = 0;
    loop {
        if opts.cancel.load(Ordering::SeqCst) {
            let _ = file.flush().await;
            return Err(format!(
                "{CANCELED}: {remote} 已在 {}{}B 处暂停（可续传）",
                opts.offset, written
            ));
        }
        let n = local
            .read(&mut buf)
            .map_err(|e| format!("sftp: 读本地 {local_path} 失败: {e}"))?;
        if n == 0 {
            break;
        }
        tokio::time::timeout(opts.io_timeout, file.write_all(&buf[..n]))
            .await
            .map_err(|_| format!("sftp: write {remote} 超时"))?
            .map_err(|e| format!("sftp: write: {e}"))?;
        written += n as u64;
        if written - last_report >= PROGRESS_STEP {
            last_report = written;
            progress(opts.offset + written, opts.total);
        }
    }
    tokio::time::timeout(opts.io_timeout, file.flush())
        .await
        .map_err(|_| format!("sftp: flush {remote} 超时"))?
        .map_err(|e| format!("sftp: flush: {e}"))?;
    progress(opts.total, opts.total);
    Ok(XferResult {
        bytes: written,
        total: opts.total,
        resumed_from: opts.offset,
        path: opts.final_path,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp(name: &str) -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!("essh-xfer-{}-{}", std::process::id(), name));
        let _ = std::fs::remove_file(&p);
        p
    }

    #[test]
    fn resume_offset_reads_part_length_and_clamps() {
        let part = tmp("a.part");
        let path = part.to_string_lossy().to_string();
        // 不存在 → 0
        assert_eq!(resume_offset(&path, 100, true), 0);
        std::fs::write(&part, vec![0u8; 40]).unwrap();
        // 正常续传：取 part 长度
        assert_eq!(resume_offset(&path, 100, true), 40);
        // 超过总大小：夹到总大小（防远端变小导致 seek 越界）
        assert_eq!(resume_offset(&path, 10, true), 10);
        // resume=false：清零并删除半成品
        assert_eq!(resume_offset(&path, 100, false), 0);
        assert!(!part.exists(), "resume=false 应删除 .part");
    }

    #[test]
    fn constants_are_sane() {
        // M2 验收要求 100MB 断点续传：上限必须远超 100MB
        assert!(MAX_FILE_BYTES >= 100 * 1024 * 1024);
        assert_eq!(PART_SUFFIX, ".part");
        assert!(CANCELED.starts_with("TRANSFER_CANCELED"));
    }
}

