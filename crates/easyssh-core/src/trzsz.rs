//! 方案 §1.1③（trzsz / Zmodem）第一步：**trzsz 协议帧识别层**（纯逻辑，无 UI、无网络、无副作用）。
//!
//! 设计依据：`EasySSH/docs/design/trzsz-zmodem-design.md`
//! - §1.1：trzsz 是**终端带内文本协议**，全帧 7-bit ASCII 安全（base64 + 文本控制符）；
//! - §2.2 方案 A：trzsz 帧走现有 `ssh-data` 文本通路（**规避 `src-tauri/src/ssh.rs:174-196`
//!   的 `from_utf8_lossy` 毁二进制问题**）；本模块只负责"识别出来并打标"，不改数据内容；
//! - §1.4 / §4.5 安全前科（Tabby CVE-2026-45036）：**检测到帧只做标记，绝不自动执行任何动作**。
//!
//! # 协议依据（魔数与帧终止条件）
//!
//! | 事实 | 依据 |
//! |---|---|
//! | 魔数 `::TRZSZ:TRANSFER:` | 官方文档的 iTerm2 触发器正则 `:(:TRZSZ:TRANSFER:[SRD]:\d+\.\d+\.\d+:\d+)`（<https://trzsz.github.io/iterm2.html>，源 README <https://gitea.com/trzsz/trzsz>） |
//! | 握手头形状 `[S\|R\|D]:<major>.<minor>.<patch>:<int>` | 同上正则（`S`=服务端发出/R=接收/D=目录传） |
//! | 帧以 `\n`（0x0A）**按行终止** | `trzsz2@1.3.0` 的 `dist/esm/buffer.js` `readLine()`：`next.indexOf(10)` 切行；`transfer.js` `recvLine()` 再剥尾部 `\r` |
//! | 帧内字符集仅 `[A-Za-z0-9#:+/=]`（+ 版本号里的 `.`） | `buffer.js` `isTrzszLetter()`：字母/数字/`# : + / =`；`transfer.js` `sendLine()` 消息体形如 `#<type>:<payload>` |
//! | 行终止符可能是 `\n` 或 `!\n`（远端 Windows 协商） | `transfer.js`：`action.newline = "!\n"` → `this.protocolNewline = "!\n"` |
//!
//! > 设计稿 §1.1 写的 `::TSI::`/`::TSZ::`/`::TRZSZ::` **前缀名与实测不符**（见上表：真实魔数是
//! > `::TRZSZ:TRANSFER:`）；本模块按**协议实际魔数**落码，并把差异记入交付说明。
//!
//! # 安全约定（强制）
//!
//! **本模块只识别、只打标。`StreamEvent::Trzsz` 不携带任何"已启动传输"的授权语义。**
//! 调用方（`src-tauri` / 前端 `ui/js/trzsz-bridge.js`）在收到 `Trzsz` 事件后**不得**自动回写 PTY、
//! 不得自动应答握手、不得自动创建工作目录或写盘——必须先**弹窗取得用户明确确认**才可激活传输状态机
//! （对齐 Tabby CVE-2026-45036：`cat` 一个伪造的 `::TRZSZ:TRANSFER:` 文件即可注入 PTY 输入）。
//!
//! # 已知限制（不掩盖）
//!
//! 1. **纯文本特征检测，存在理论误判**：伪造一条**完整合法**的握手行（`cat` / `printf` 出来）
//!    仍会被判为 `Trzsz`。文本层无法区分"真协议"与"打印出来的假协议"——这正是"必须用户确认"的原因。
//! 2. **魔数在任意位置都算候选**（与官方 iTerm2 触发器正则 `:(:TRZSZ:TRANSFER:...)` 一致，正则
//!    本身无行锚点；真实握手也常常紧跟在 shell 提示符 `$ ` 之后同一行内）。这条选择的直接后果：
//!    交互回显的 `echo ::TRZSZ:TRANSFER:`（魔数在行中）**会**被识别为"候选帧"，但因帧体为空而
//!    判 `Malformed` ⇒ **原文仍 100% 原样透传给终端**，只多出一个"可疑"信号，不激活任何动作。
//!    若改用"魔数必须在行首"的保守策略，行内起手的**真握手会被漏检**——两害相权取"不丢字节 + 只标记"。
//! 3. 本层假设输入是 **UTF-8 合法文本**（base64 帧天然满足）。非 UTF-8 字节应在
//!    `src-tauri/src/ssh.rs` 的二进制旁路（设计稿 §2.2 方案 B，Phase 3）处理，不在本层。
//! 4. 超长帧（默认 >16 MiB）**丢弃字节**并报 `ParseError::TooLong`——这是唯一违反
//!    "字节零改动"的路径，且只发生在异常/攻击性输入下；其余所有路径字节序与内容严格不变。
//! 5. 本层有最多 `MAGIC.len()-1 = 11` 字节的**回看保留**：仅当缓冲末尾恰好是魔数的真前缀时
//!    才暂不吐出（否则无法跨 chunk 识别）。普通终端文本不触发（不含 `::TRZSZ:` 前缀）。

use std::fmt;

/// trzsz 帧魔数（服务端 `trz`/`tsz` 发出的文本帧以此开头）。
pub const MAGIC: &str = "::TRZSZ:TRANSFER:";

/// 单帧默认上限：16 MiB（超过即丢弃并报 [`ParseError::TooLong`]）。
pub const DEFAULT_MAX_FRAME_BYTES: usize = 16 * 1024 * 1024;

/// 一条被识别出的 trzsz 帧（**仅标记，不代表已授权传输**）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrzszFrame {
    /// 帧原文：**不含行终止符**（已剥掉 `\n`，以及其前的 `\r` / `!`）。
    ///
    /// 语义对齐 `trzsz2` 的 `TrzszBuffer.readLine()`（返回行内容，不含 `\n`）；
    /// 下游协议层若要回写 PTY，**由它自己补终止符**（`\n` 或协商出的 `!\n`）。
    pub raw: String,
}

impl TrzszFrame {
    /// 魔数之后的部分（可能为空串，理论上不会——空体在识别阶段已被判 malformed）。
    pub fn body(&self) -> &str {
        self.raw.strip_prefix(MAGIC).unwrap_or("")
    }

    /// 握手方向位：`S`（服务端发送/下载）、`R`（服务端接收/上传）、`D`（目录传输）。
    ///
    /// 仅当本条是**握手帧**（`::TRZSZ:TRANSFER:<S|R|D>:<ver>:<int>`）时返回 `Some`；
    /// 数据/控制帧（`#<type>:<payload>` 形态）返回 `None`。
    pub fn mode(&self) -> Option<char> {
        if !self.is_handshake() {
            return None;
        }
        self.body().chars().next()
    }

    /// 是否为首帧握手（`[SRD]:<major>.<minor>.<patch>[:<int>]`）。
    pub fn is_handshake(&self) -> bool {
        handshake_rest(self.body()).is_some()
    }
}

/// 识别失败的分类。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ParseError {
    /// 单帧超过上限（字节数），该帧内容**已被丢弃**。
    TooLong(usize),
    /// 魔数之后的内容不符合 trzsz 帧语法（字符集或头部形状不符）。
    ///
    /// 注意：malformed 时**原文仍会作为 [`StreamEvent::Terminal`] 原样透传**，
    /// 这里只是额外给上层一个"看起来像帧但语法不对"的可疑信号。
    Malformed,
}

impl fmt::Display for ParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ParseError::TooLong(n) => write!(f, "trzsz frame too long: {n} bytes"),
            ParseError::Malformed => write!(f, "trzsz frame malformed"),
        }
    }
}

impl std::error::Error for ParseError {}

/// 流式识别产出的事件。
///
/// **字节守恒约定**：把所有 `Terminal` 的字符串按产出顺序拼接，等于输入流中被判定为
/// "非帧"的那部分原文（`TooLong` 被丢弃的那一帧除外，见模块级"已知限制"第 4 条）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StreamEvent {
    /// 普通终端数据：**原样、原序**，调用方应直接喂给 xterm.js，不得改写。
    Terminal(String),
    /// 识别到一条 trzsz 帧：**仅标记**。是否进入传输态必须由用户确认后决定。
    Trzsz(TrzszFrame),
    /// 识别层报错（不中断流；调用方可记录/展示，但不得据此自动动作）。
    ParseError(ParseError),
}

/// 流式 trzsz 帧识别器（每会话一个，状态极小：待定缓冲 + 是否已在帧内）。
///
/// 工作方式：按**行**切分，行内含 [`MAGIC`] 且魔数之后到行尾的内容满足帧语法时产出 `Trzsz`，
/// 否则原文透传 + `ParseError::Malformed`。跨 chunk 切分（含切在魔数中间）由
/// "末尾魔数真前缀回看"保证不误判、不丢字节。
#[derive(Debug, Clone)]
pub struct TrzszDetector {
    /// 尚未分类的尾部缓冲（可能是半行，或半截魔数）。
    pending: String,
    /// 是否已进入"正在累积一条帧行"的状态。
    in_frame: bool,
    /// 单帧上限（字节）。
    max_frame_bytes: usize,
}

impl Default for TrzszDetector {
    fn default() -> Self {
        Self::new()
    }
}

impl TrzszDetector {
    /// 用默认上限（[`DEFAULT_MAX_FRAME_BYTES`]）新建。
    pub fn new() -> Self {
        Self {
            pending: String::new(),
            in_frame: false,
            max_frame_bytes: DEFAULT_MAX_FRAME_BYTES,
        }
    }

    /// 指定单帧上限（测试与小流量场景用；生产建议默认 16 MiB）。
    pub fn with_max_frame_bytes(max_frame_bytes: usize) -> Self {
        Self { max_frame_bytes, ..Self::new() }
    }

    /// 当前单帧上限。
    pub fn max_frame_bytes(&self) -> usize {
        self.max_frame_bytes
    }

    /// 是否正处在一条未完成的帧行内（供上层做"疑似传输中"的 UI 提示，不授权传输）。
    pub fn in_frame(&self) -> bool {
        self.in_frame
    }

    /// 喂入一段终端数据（UTF-8 文本），返回本次可产出的事件序列。
    ///
    /// 事件顺序即字节顺序；`Terminal` 与 `Trzsz`/`ParseError` 可交错出现在同一批次里。
    pub fn feed(&mut self, chunk: &str) -> Vec<StreamEvent> {
        let mut out: Vec<StreamEvent> = Vec::new();
        if chunk.is_empty() {
            return out;
        }
        self.pending.push_str(chunk);

        loop {
            if !self.in_frame {
                match find_magic(&self.pending) {
                    None => {
                        // 没有帧起点：吐出除"末尾魔数真前缀"以外的全部内容。
                        let keep = safe_keep_len(&self.pending);
                        let cut = self.pending.len() - keep;
                        if cut == 0 {
                            break; // 整个缓冲都是可能的魔数前缀，等下一 chunk
                        }
                        let text = self.pending[..cut].to_string();
                        self.pending.drain(..cut);
                        out.push(StreamEvent::Terminal(text));
                        break;
                    }
                    Some(idx) => {
                        if idx > 0 {
                            // 帧起点之前的部分是普通终端数据，原样吐出。
                            let text = self.pending[..idx].to_string();
                            self.pending.drain(..idx);
                            out.push(StreamEvent::Terminal(text));
                        }
                        self.in_frame = true;
                    }
                }
            }

            // in_frame：等待行终止符 '\n'。
            match self.pending.find('\n') {
                Some(nl) => {
                    let mut line: String = self.pending[..=nl].to_string();
                    self.pending.drain(..=nl);
                    self.in_frame = false;
                    let content = strip_terminator(&line);
                    if content.len() > self.max_frame_bytes {
                        out.push(StreamEvent::ParseError(ParseError::TooLong(content.len())));
                    } else if is_valid_frame_body(&content) {
                        out.push(StreamEvent::Trzsz(TrzszFrame { raw: content }));
                    } else {
                        // 语法不符：原文原样透传（字节守恒），另加一条可疑信号。
                        line.shrink_to_fit();
                        out.push(StreamEvent::Terminal(line));
                        out.push(StreamEvent::ParseError(ParseError::Malformed));
                    }
                    continue;
                }
                None => {
                    if self.pending.len() > self.max_frame_bytes {
                        // 行还没结束就超限：丢弃并复位（唯一会丢字节的路径）。
                        let n = self.pending.len();
                        self.pending.clear();
                        self.in_frame = false;
                        out.push(StreamEvent::ParseError(ParseError::TooLong(n)));
                    }
                    break;
                }
            }
        }

        out
    }

    /// 流结束（EOF / 会话关闭）：把残留缓冲按普通终端数据处理。
    ///
    /// 残留的半条帧行也按 `Terminal` 吐出（**不丢字节**，也不宣称是帧）。
    pub fn finish(&mut self) -> Vec<StreamEvent> {
        let mut out = Vec::new();
        if !self.pending.is_empty() {
            let text = std::mem::take(&mut self.pending);
            out.push(StreamEvent::Terminal(text));
        }
        self.in_frame = false;
        out
    }
}

/// 剥掉行终止符：`\n` → 可选前导 `!`（远端 Windows 协商的 `!\n`）与 `\r`。
///
/// 顺序按 `trzsz2` 的 `recvLine()`：先剥 `\r`，再剥协商出来的 `!`。
fn strip_terminator(line: &str) -> String {
    let mut s = line;
    if let Some(x) = s.strip_suffix('\n') {
        s = x;
    }
    if let Some(x) = s.strip_suffix('\r') {
        s = x;
    }
    if let Some(x) = s.strip_suffix('!') {
        s = x;
    }
    s.to_string()
}

/// 帧体校验：魔数开头 + 非空 + **字符集合法**（`[A-Za-z0-9#:+/=.]`）。
///
/// 为什么只卡字符集、不强制握手形状：握手首帧形如 `[SRD]:<ver>:<int>`，而后续数据/控制帧的
/// 体内是 `transfer.js` `sendLine()` 的 `#<type>:<payload>`（服务端可能在魔数后保留方向位，
/// 也可能直接给 `#...`），两种前缀都存在。字符集是**协议本身的不变量**（`isTrzszLetter()`），
/// 比形状更稳；形状只用于 [`TrzszFrame::is_handshake`] 这类语义判断，不作为"是否帧"的门槛。
fn is_valid_frame_body(content: &str) -> bool {
    let Some(rest) = content.strip_prefix(MAGIC) else {
        return false;
    };
    !rest.is_empty() && rest.chars().all(is_frame_char)
}

/// 帧允许的字符集（源自 `trzsz2` `isTrzszLetter()`，另加版本号需要的 `.`）。
fn is_frame_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || matches!(c, '#' | ':' | '+' | '/' | '=' | '.')
}

/// 校验握手体：`<S|R|D>:<uint>.<uint>.<uint>[:<uint>]`，通过则返回方向位。
fn handshake_rest(rest: &str) -> Option<char> {
    let bytes = rest.as_bytes();
    let mode = *bytes.first()?;
    if !matches!(mode, b'S' | b'R' | b'D') {
        return None;
    }
    if bytes.get(1) != Some(&b':') {
        return None;
    }
    let tail = &rest[2..];
    // 形如 2.2.4 或 2.2.4:0
    let (ver, trailing_idx) = match tail.split_once(':') {
        Some((v, idx)) => (v, Some(idx)),
        None => (tail, None),
    };
    let mut parts = ver.split('.');
    for _ in 0..3 {
        let p = parts.next()?;
        if p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
    }
    if parts.next().is_some() {
        return None;
    }
    if let Some(idx) = trailing_idx {
        if idx.is_empty() || !idx.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
    }
    Some(mode as char)
}

/// 在缓冲里找魔数起点的位置（**不限位置**，与官方 iTerm2 触发器正则一致：正则无行锚点）。
fn find_magic(s: &str) -> Option<usize> {
    s.find(MAGIC)
}

/// 缓冲末尾需要"留在手里"的字节数：能作为魔数**真前缀**的最长后缀长度。
///
/// 这是"跨 chunk 切在魔数中间"不误判的关键：`::TRZ` 不被当成普通文本吐出去。
fn safe_keep_len(s: &str) -> usize {
    let bytes = s.as_bytes();
    let max = (MAGIC.len() - 1).min(bytes.len());
    for k in (1..=max).rev() {
        let candidate = &bytes[bytes.len() - k..];
        if MAGIC.as_bytes().starts_with(candidate) {
            return k;
        }
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 把所有 `Terminal` 事件按序拼起来（验证"字节守恒"）。
    fn terminals(evs: &[StreamEvent]) -> String {
        let mut s = String::new();
        for e in evs {
            if let StreamEvent::Terminal(t) = e {
                s.push_str(t);
            }
        }
        s
    }

    fn frames(evs: &[StreamEvent]) -> Vec<String> {
        evs.iter()
            .filter_map(|e| match e {
                StreamEvent::Trzsz(f) => Some(f.raw.clone()),
                _ => None,
            })
            .collect()
    }

    fn errors(evs: &[StreamEvent]) -> Vec<ParseError> {
        evs.iter()
            .filter_map(|e| match e {
                StreamEvent::ParseError(p) => Some(*p),
                _ => None,
            })
            .collect()
    }

    /// ①纯终端文本原样透传（含中文/控制字符/`\r\n`，字节完全一致）。
    #[test]
    fn terminal_text_passes_through_byte_identical() {
        let input = "$ ls -l\r\n总用量 12\r\n-rw-r--r-- 1 u u 0 x.txt\r\n\x1b[1;32mok\x1b[0m\r\n$ ";
        let mut det = TrzszDetector::new();
        // 故意切成不等长多段，模拟 ssh-data 的 10ms/32KB 合批
        let mut got = String::new();
        for chunk in ["$ ls", " -l\r\n总用量 1", "2\r\n-rw-r--r-- 1 u u 0 x.txt\r\n\x1b[1;3", "2mok\x1b[0m\r\n$ "] {
            got.push_str(&terminals(&det.feed(chunk)));
        }
        got.push_str(&terminals(&det.finish()));
        assert_eq!(got, input, "终端字节必须完全一致");
        assert!(frames(&det.feed("")).is_empty());
        assert!(det.feed("").is_empty(), "空 chunk 不产出事件");
    }

    /// ②完整帧被识别为 `Trzsz`（握手帧），且原终止符不进 `raw`。
    #[test]
    fn complete_handshake_frame_is_detected() {
        let mut det = TrzszDetector::new();
        let evs1 = det.feed("$ ");
        assert_eq!(terminals(&evs1), "$ ");
        assert!(frames(&evs1).is_empty());

        let evs2 = det.feed("::TRZSZ:TRANSFER:S:2.2.4:0\r\n");
        assert_eq!(frames(&evs2), vec!["::TRZSZ:TRANSFER:S:2.2.4:0".to_string()]);
        assert!(terminals(&evs2).is_empty(), "帧不应重复喂给终端");
        assert!(errors(&evs2).is_empty());

        // 数据/控制帧（`#<type>:<payload>` 形态）同样识别
        let evs3 = det.feed("::TRZSZ:TRANSFER:S:#NUM:1234\r\n");
        assert_eq!(frames(&evs3), vec!["::TRZSZ:TRANSFER:S:#NUM:1234".to_string()]);
    }

    /// ②b `TrzszFrame` 的方向位/握手判定。
    #[test]
    fn frame_accessors() {
        let mut det = TrzszDetector::new();
        let evs = det.feed("::TRZSZ:TRANSFER:R:1.0.3:7\n::TRZSZ:TRANSFER:D:1.0.3\n");
        let fr: Vec<&TrzszFrame> = evs
            .iter()
            .filter_map(|e| match e {
                StreamEvent::Trzsz(f) => Some(f),
                _ => None,
            })
            .collect();
        assert_eq!(fr.len(), 2);
        assert_eq!(fr[0].mode(), Some('R'));
        assert!(fr[0].is_handshake());
        assert_eq!(fr[1].mode(), Some('D'));
        assert_eq!(fr[1].body(), "D:1.0.3");
    }

    /// ③帧跨 chunk 边界（切在魔数中间，2~3 段）仍正确识别。
    #[test]
    fn frame_split_across_chunk_boundaries() {
        let frame = "::TRZSZ:TRANSFER:R:1.0.0:0\r\n";
        let mut det = TrzszDetector::new();
        let mut got = String::new();
        let mut fr: Vec<String> = Vec::new();
        // 切点故意落在魔数内部（"::TRZ" + "SZ:TRA"）与头部内部
        for chunk in ["::TRZ", "SZ:TRA", "NSFER:R:1.0.0:0\r\n"] {
            let evs = det.feed(chunk);
            got.push_str(&terminals(&evs));
            fr.extend(frames(&evs));
        }
        assert_eq!(fr, vec!["::TRZSZ:TRANSFER:R:1.0.0:0".to_string()]);
        assert_eq!(got, "", "半帧期间不得把字节当终端输出吐出去（否则会乱码）");

        // 逐字节喂（最坏切分）也必须识别
        let mut det2 = TrzszDetector::new();
        let mut fr2: Vec<String> = Vec::new();
        let mut out2 = String::new();
        for i in 0..frame.len() {
            let evs = det2.feed(&frame[i..i + 1]);
            fr2.extend(frames(&evs));
            out2.push_str(&terminals(&evs));
        }
        assert_eq!(fr2, vec!["::TRZSZ:TRANSFER:R:1.0.0:0".to_string()]);
        assert_eq!(out2, "");
    }

    /// ④魔数前缀被切断（只喂 `::TRZSZ:` 后接无关文本）不得误判，且字节不丢。
    #[test]
    fn truncated_magic_prefix_is_not_a_frame() {
        let mut det = TrzszDetector::new();
        let mut got = String::new();
        let mut fr = Vec::new();
        for chunk in ["::TRZSZ:", "abc def\n"] {
            let evs = det.feed(chunk);
            got.push_str(&terminals(&evs));
            fr.extend(frames(&evs));
        }
        got.push_str(&terminals(&det.finish()));
        assert!(fr.is_empty(), "半截魔数 + 无关文本不得判为帧");
        assert_eq!(got, "::TRZSZ:abc def\n", "字节必须完全一致");
        assert!(!det.in_frame());
    }

    /// ④b 行中断流（`finish`）也不丢字节、不误判。
    #[test]
    fn finish_drains_partial_buffer_as_terminal() {
        let mut det = TrzszDetector::new();
        let mut got = terminals(&det.feed("::TRZSZ:TRANS"));
        got.push_str(&terminals(&det.finish()));
        assert_eq!(got, "::TRZSZ:TRANS");
    }

    /// ⑤超长帧触发 `ParseError::TooLong`（有换行 / 无换行两条路径）。
    #[test]
    fn overlong_frame_reports_too_long() {
        // 路径 A：行未结束就超过上限（流式保护，防内存爆炸）
        let mut det = TrzszDetector::with_max_frame_bytes(64);
        let big = format!("{MAGIC}{}", "A".repeat(200));
        let evs = det.feed(&big);
        assert_eq!(errors(&evs), vec![ParseError::TooLong(big.len())]);
        assert!(frames(&evs).is_empty());
        // 复位后普通文本照常透传
        let evs2 = det.feed("ok\n");
        assert_eq!(terminals(&evs2), "ok\n");
        assert!(errors(&evs2).is_empty());

        // 路径 B：行已结束但整行超限
        let mut det2 = TrzszDetector::with_max_frame_bytes(64);
        let big2 = format!("{MAGIC}{}\n", ":".repeat(200));
        let evs3 = det2.feed(&big2);
        assert_eq!(errors(&evs3), vec![ParseError::TooLong(big2.len() - 1)]);
        assert!(frames(&evs3).is_empty());
    }

    /// ⑥终端文本里恰好含魔数子串但非帧（`echo ::TRZSZ:TRANSFER:`）——两种形态都覆盖。
    ///
    /// 判定策略（**已明确记录为设计选择，不是"已解决"**）：魔数出现在任意位置都算候选
    /// （对齐官方 iTerm2 触发器正则，它没有行锚点；真实握手常紧跟在提示符后同一行）。
    /// 是否真的算帧，取决于"魔数之后到行尾的内容"是否满足帧语法：
    /// - 形态 1（交互回显 `echo ::TRZSZ:TRANSFER:`）：魔数后为空 ⇒ **不算帧**；原文原样透传，
    ///   只多一条 `Malformed` 可疑信号（不激活任何动作）；
    /// - 形态 2（`cat` 出的裸魔数行）：同上，透传 + `Malformed`。
    ///
    /// ⇒ **`Malformed` 只是"看起来像帧但语法不对"的提示，绝不等于"开始传输"**。
    #[test]
    fn echo_of_magic_is_plain_text() {
        // 形态 1：交互回显整行 `echo ::TRZSZ:TRANSFER:`（魔数在行中）
        let mut det = TrzszDetector::new();
        let input = "echo ::TRZSZ:TRANSFER:\r\n";
        let evs = det.feed(input);
        assert!(frames(&evs).is_empty(), "echo 行不得判为帧");
        assert_eq!(terminals(&evs), input, "字节必须完全一致（含行终止符）");
        assert_eq!(errors(&evs), vec![ParseError::Malformed], "只允许一条可疑信号");

        // 形态 2：输出里恰好有一行裸魔数（如 `cat` 文件），魔数后同样为空
        let mut det2 = TrzszDetector::new();
        let input2 = "::TRZSZ:TRANSFER:\r\n";
        let evs2 = det2.feed(input2);
        assert!(frames(&evs2).is_empty(), "空体不是合法帧");
        assert_eq!(terminals(&evs2), input2, "原文仍然原样透传（字节守恒）");
        assert_eq!(errors(&evs2), vec![ParseError::Malformed]);
        assert!(!det2.in_frame());
    }

    /// ⑦已知限制的显式记录：伪造"完整合法"握手行**会被**判为帧（文本层无法区分）。
    ///
    /// 这正是"检测到帧只打标、必须用户确认后才可激活"（Tabby CVE-2026-45036 教训）的原因。
    #[test]
    fn forged_valid_handshake_is_indistinguishable_documented_limitation() {
        let mut det = TrzszDetector::new();
        let evs = det.feed("::TRZSZ:TRANSFER:S:2.2.4:0\n");
        assert_eq!(frames(&evs), vec!["::TRZSZ:TRANSFER:S:2.2.4:0".to_string()]);
        // 关键：识别层不做任何动作（无回写、无状态授权），只产出事件。
        assert!(terminals(&evs).is_empty());
    }

    /// ⑧一帧之后紧跟终端文本 / 多帧连发 / `!\n` 终止符（远端 Windows 协商）。
    #[test]
    fn interleaved_frames_and_terminal_output() {
        let mut det = TrzszDetector::new();
        let mut got = String::new();
        let mut fr = Vec::new();
        for chunk in [
            "line1\n",
            "::TRZSZ:TRANSFER:S:2.2.4:0!\n",
            "mid\n",
            "::TRZSZ:TRANSFER:S:#NUM:99\r\n",
            "tail\n",
        ] {
            let evs = det.feed(chunk);
            got.push_str(&terminals(&evs));
            fr.extend(frames(&evs));
        }
        assert_eq!(fr, vec![
            "::TRZSZ:TRANSFER:S:2.2.4:0".to_string(),
            "::TRZSZ:TRANSFER:S:#NUM:99".to_string(),
        ]);
        assert_eq!(got, "line1\nmid\ntail\n");
    }

    /// ⑨非帧字符集（带空格/中文）不当帧，且不丢字节。
    #[test]
    fn non_frame_charset_is_not_a_frame() {
        let mut det = TrzszDetector::new();
        let input = "::TRZSZ:TRANSFER: 空格 不是帧\n";
        let evs = det.feed(input);
        assert!(frames(&evs).is_empty());
        assert_eq!(terminals(&evs), input);
        assert_eq!(errors(&evs), vec![ParseError::Malformed]);
    }
}
