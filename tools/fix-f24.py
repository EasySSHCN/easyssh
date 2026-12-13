# -*- coding: utf-8 -*-
"""F-24 修复：SFTP 弹层关不掉（✕ 命中小、Back 会顺带断连）
1) 给弹层 ✕ 一个 44x44 的点击区；
2) TerminalPage 增加 onBackPress：弹层/菜单打开时只关它们并吃掉返回键，不断开连接。
"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TerminalPage.ets")
src = io.open(p, encoding="utf-8").read()

# ---- 1) sftpSheet 里的 ✕ 放大点击区 ----
old_close = """        Text('✕')
          .fontSize(13).fontColor('#8aa0b4')
          .onClick(() => { this.sftpOverlayOpen = false; })"""
new_close = """        Text('✕')
          .fontSize(16).fontColor('#c8d6e2')
          .width(44).height(44).textAlign(TextAlign.Center)
          .onClick(() => { this.sftpOverlayOpen = false; })"""
n_close = src.count(old_close)
if n_close:
    src = src.replace(old_close, new_close, 1)

# ---- 2) onBackPress：优先关浮层，避免 Back 触发页面返回/断连 ----
hook = """  onBackPress(): boolean {
    // F-24：浮层/菜单打开时，返回键只关它们，不下沉到页面返回（否则会断开会话）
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
    return false;
  }

"""
anchor = "  build() {"
n_hook = 0
if "onBackPress(): boolean" not in src:
    idx = src.find(anchor)
    if idx > 0:
        src = src[:idx] + hook + src[idx:]
        n_hook = 1

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("close-hitarea patched:", n_close, "| onBackPress added:", n_hook)
