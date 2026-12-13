# -*- coding: utf-8 -*-
"""F-24 真修：既有 onBackPress 在 connected 时一律 disconnect()，
导致 SFTP 弹层里按返回键会断开会话。改为先关浮层，再考虑断开。"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TerminalPage.ets")
src = io.open(p, encoding="utf-8").read()

old = """  onBackPress(): boolean {
    if (this.connected || this.busy) {
      this.bridge.disconnect();
      return true;
    }
    return false;
  }"""

new = """  onBackPress(): boolean {
    // F-24：返回键先关浮层（SFTP 弹层/菜单/子菜单/会话抽屉），不要顺带断开会话
    if (this.sftpOverlayOpen) {
      this.sftpOverlayOpen = false;
      return true;
    }
    if (this.subMenu !== '') {
      this.subMenu = '';
      return true;
    }
    if (this.menuOpen) {
      this.menuOpen = false;
      return true;
    }
    if (this.sessionDrawerOpen) {
      this.sessionDrawerOpen = false;
      return true;
    }
    if (this.connected || this.busy) {
      this.bridge.disconnect();
      return true;
    }
    return false;
  }"""

n = src.count(old)
if n:
    src = src.replace(old, new, 1)
io.open(p, "w", encoding="utf-8", newline="").write(src)
print("onBackPress patched:", n)
