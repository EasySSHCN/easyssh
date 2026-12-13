/* EasySSH v4 (Tauri 2) — 桌面入口。
 * v5.2.10-android 适配：Builder 组装与全部 IPC 命令已迁至 lib.rs（easyssh_lib::run），
 * 桌面行为不变；移动端由 #[cfg_attr(mobile, tauri::mobile_entry_point)] 提供 JNI 入口。 */
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    easyssh_lib::run();
}
