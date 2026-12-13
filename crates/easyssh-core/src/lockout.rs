//! 方案 §3.3④：会话锁定（状态机 + 闲置自动锁策略）。
//!
//! 本模块只做"策略存储 + 锁定状态机"：
//! - `LockoutPolicy` 存约定快捷键字符串（如 "Ctrl+Shift+L"），**不注册系统热键**——
//!   热键注册属 src-tauri 层/前端接线；本库只存策略。
//! - `LockoutManager` 用 `std::time::Instant` 做闲置计时；锁定后 `should_lock` 仍
//!   返回 true 直到 `unlock` 口令比对成功；`lock()` 后 `last_activity` 保留，
//!   供解锁后恢复计时。
//! - 口令不做存储、不做密码学：`unlock` 只比对调用方传入的 `expected`，
//!   不匹配返回 `LockError::BadPassphrase`。

use std::time::{Duration, Instant};

/// 会话锁定策略：闲置超时秒数 + 锁定快捷键约定字符串（仅存储，不注册热键）。
#[derive(Debug, Clone)]
pub struct LockoutPolicy {
    /// 闲置多久后自动锁（秒）。`touch` 会重置该计时。
    pub idle_timeout_secs: u64,
    /// 锁定快捷键约定字符串，默认 "Ctrl+Shift+L"。热键注册由 src-tauri/前端负责。
    pub lock_shortcut: String,
}

impl Default for LockoutPolicy {
    fn default() -> Self {
        Self { idle_timeout_secs: 300, lock_shortcut: "Ctrl+Shift+L".to_string() }
    }
}

/// 锁定状态：是否已锁 + 最近一次活动时刻（None = 尚未有过活动）。
#[derive(Debug, Clone)]
pub struct LockoutState {
    pub locked: bool,
    pub last_activity: Option<Instant>,
}

/// 锁定操作错误。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LockError {
    /// 口令比对失败（不存明文，比对用调用方传入的 expected）。
    BadPassphrase,
    /// 已处于锁定态。
    AlreadyLocked,
    /// 未处于锁定态（如未锁定时调用 unlock）。
    NotLocked,
}

/// 会话锁定管理器：策略 + 状态机（touch / should_lock / lock / unlock）。
#[derive(Debug, Clone)]
pub struct LockoutManager {
    pub policy: LockoutPolicy,
    pub state: LockoutState,
}

impl LockoutManager {
    pub fn new(policy: LockoutPolicy) -> Self {
        Self { policy, state: LockoutState { locked: false, last_activity: None } }
    }

    /// 记录用户活动：重置闲置计时（解锁后同样适用）。
    pub fn touch(&mut self) {
        self.state.last_activity = Some(Instant::now());
    }

    /// 是否应锁定：未锁定 且 已有活动 且 距上次活动 ≥ idle_timeout_secs。
    /// 锁定后仍返回 true，直到 unlock 成功（由调用方据此保持锁屏覆盖）。
    pub fn should_lock(&self) -> bool {
        if self.state.locked {
            return true;
        }
        match self.state.last_activity {
            Some(t) => t.elapsed() >= Duration::from_secs(self.policy.idle_timeout_secs),
            None => false,
        }
    }

    /// 上锁。重复上锁返回 AlreadyLocked。last_activity 保留（解锁后恢复计时）。
    pub fn lock(&mut self) -> Result<(), LockError> {
        if self.state.locked {
            return Err(LockError::AlreadyLocked);
        }
        self.state.locked = true;
        Ok(())
    }

    /// 解锁：口令比对（调用方传 expected），成功则解除锁定并重置闲置计时。
    pub fn unlock(&mut self, passphrase: &str, expected: &str) -> Result<(), LockError> {
        if !self.state.locked {
            return Err(LockError::NotLocked);
        }
        if passphrase != expected {
            return Err(LockError::BadPassphrase);
        }
        self.state.locked = false;
        self.touch();
        Ok(())
    }

    pub fn is_locked(&self) -> bool {
        self.state.locked
    }

    /// 测试助手：把 last_activity 回拨 secs 秒，模拟闲置超时（仅 #[cfg(test)]）。
    #[cfg(test)]
    fn force_idle(&mut self, secs: u64) {
        if let Some(t) = self.state.last_activity {
            self.state.last_activity =
                Some(t.checked_sub(Duration::from_secs(secs)).unwrap_or(t - Duration::from_secs(1)));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mgr() -> LockoutManager {
        LockoutManager::new(LockoutPolicy { idle_timeout_secs: 60, ..Default::default() })
    }

    /// ① 初始未锁。
    #[test]
    fn initial_unlocked() {
        let m = mgr();
        assert!(!m.is_locked());
        assert!(!m.should_lock()); // 无活动记录，不应锁
    }

    /// ② touch 后（超时前）should_lock=false。
    #[test]
    fn touch_resets_idle() {
        let mut m = mgr();
        m.touch();
        assert!(!m.should_lock());
    }

    /// ③ 超时后 should_lock=true（force_idle 回拨 Instant 模拟闲置）。
    #[test]
    fn idle_triggers_lock() {
        let mut m = mgr();
        m.touch();
        m.force_idle(120); // > idle_timeout_secs=60
        assert!(m.should_lock());
    }

    /// ④ lock 后 is_locked=true；重复 lock → AlreadyLocked；锁定后 should_lock 仍 true。
    #[test]
    fn lock_and_already_locked() {
        let mut m = mgr();
        m.lock().unwrap();
        assert!(m.is_locked());
        assert!(m.should_lock()); // 锁定语义：保持 true 直到 unlock
        assert_eq!(m.lock(), Err(LockError::AlreadyLocked));
    }

    /// ⑤ unlock 错误口令 → BadPassphrase 且仍锁。
    #[test]
    fn unlock_bad_passphrase_keeps_locked() {
        let mut m = mgr();
        m.lock().unwrap();
        assert_eq!(m.unlock("wrong", "secret"), Err(LockError::BadPassphrase));
        assert!(m.is_locked());
    }

    /// ⑥ unlock 正确 → 解锁且计时重置（should_lock 立即回到 false）。
    #[test]
    fn unlock_correct_resets_idle() {
        let mut m = mgr();
        m.touch();
        m.force_idle(120);
        m.lock().unwrap();
        m.unlock("secret", "secret").unwrap();
        assert!(!m.is_locked());
        assert!(!m.should_lock()); // touch 已重置计时
    }
}
