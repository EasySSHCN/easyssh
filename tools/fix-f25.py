# -*- coding: utf-8 -*-
"""F-25：终端路由到不了「传输」Tab，导致传输中看不到队列/无法暂停。
最小改法：在已验证可用的 SFTP 弹层（bindContentCover）里嵌一块「传输任务」区，
直接复用 TransferHub.all() / pause() / resume() / cancel()。
"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TerminalPage.ets")
src = io.open(p, encoding="utf-8").read()

# 1) import 扩展
old_imp = "import { TransferHub } from './TransferQueue';"
new_imp = "import { TransferHub, XferTask, XferState } from './TransferQueue';"
if old_imp in src:
    src = src.replace(old_imp, new_imp, 1)

# 2) sftpSheet 里插入任务区（放在 Scroll 之后、Column 结束之前）
old_tail = """      .width('100%').align(Alignment.Top).scrollBar(BarState.Auto).layoutWeight(1)
    }
    .width('100%').height('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 10 })"""
new_tail = """      .width('100%').align(Alignment.Top).scrollBar(BarState.Auto).layoutWeight(1)
      // F-25：终端路由到不了底部「传输」Tab —— 队列与暂停/继续在这里给
      this.xferSection()
    }
    .width('100%').height('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 10 })"""
n_tail = src.count(old_tail)
src = src.replace(old_tail, new_tail, 1)

# 3) 新增 xferSection builder（紧跟 sftpSheet 之后）
builder = """
  /** F-25：SFTP 弹层内的传输任务区（进度 + 暂停/继续/取消），替代不可达的「传输」Tab */
  @Builder
  xferSection() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text('传输任务')
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor('#fbbf24').layoutWeight(1)
        Text('刷新')
          .fontSize(12).fontColor('#8aa0b4')
          .width(52).height(32).textAlign(TextAlign.Center)
          .onClick(() => { this.xferTick = this.xferTick + 1; })
      }
      .width('100%')

      ForEach(TransferHub.all(), (it: XferTask) => {
        Row({ space: 8 }) {
          Text(`${it.direction === 'down' ? '↓' : '↑'} ${it.name}`)
            .fontSize(12).fontColor('#e6eef5').maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
          Text(`${it.progress}% · ${this.fmtB(it.transferred)}/${this.fmtB(it.total)}`)
            .fontSize(11).fontColor(it.state === XferState.Failed ? '#f87171' : '#8aa0b4')
            .maxLines(1)
          if (it.state === XferState.Running) {
            Text('暂停').fontSize(11).fontColor('#fbbf24').width(44).height(30)
              .textAlign(TextAlign.Center)
              .onClick(() => { TransferHub.pause(it.id); this.xferTick = this.xferTick + 1; })
          }
          if (it.state === XferState.Paused || it.state === XferState.Queued) {
            Text('继续').fontSize(11).fontColor('#34d399').width(44).height(30)
              .textAlign(TextAlign.Center)
              .onClick(() => { TransferHub.resume(it.id); this.xferTick = this.xferTick + 1; })
          }
          Text('取消').fontSize(11).fontColor('#8aa0b4').width(44).height(30)
            .textAlign(TextAlign.Center)
            .onClick(() => { TransferHub.cancel(it.id); this.xferTick = this.xferTick + 1; })
        }
        .width('100%').padding({ top: 2, bottom: 2 })
      }, (it: XferTask) => `${it.id}-${it.state}-${it.progress}`)

      if (TransferHub.all().length === 0) {
        Text('暂无任务').fontSize(11).fontColor('#6b7b8a').width('100%')
      }
    }
    .width('100%')
    .padding(8)
    .borderRadius(10)
    .backgroundColor('#101922')
    .alignItems(HorizontalAlign.Start)
    .visibility(this.xferTick >= 0 ? Visibility.Visible : Visibility.Visible)
  }

  private fmtB(n: number): string {
    if (!Number.isFinite(n) || n <= 0) {
      return '0B';
    }
    if (n >= 1048576) {
      return `${(n / 1048576).toFixed(1)}MB`;
    }
    return `${Math.max(1, Math.round(n / 1024))}KB`;
  }
"""
anchor = "  /** 竖屏 SFTP 覆盖层（溢出菜单 SFTP 跳转；复用原 sftpPanel builder，数据面不变） */"
n_builder = 0
if anchor in src and "xferSection() {" not in src:
    src = src.replace(anchor, builder + "\n" + anchor, 1)
    n_builder = 1

# 4) 新增 @State xferTick（用于刷新）
state_anchor = "  @State sftpOverlayOpen: boolean = false;"
state_new = "  @State sftpOverlayOpen: boolean = false;\n  /** F-25：任务区刷新滴答（递增即触发重建） */\n  @State xferTick: number = 0;"
n_state = 0
if state_anchor in src and "xferTick: number" not in src:
    src = src.replace(state_anchor, state_new, 1)
    n_state = 1

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("import:", old_imp in src, "| tail-insert:", n_tail, "| builder:", n_builder, "| state:", n_state)
