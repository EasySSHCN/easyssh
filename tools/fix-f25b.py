# -*- coding: utf-8 -*-
"""F-25b：任务区显示「暂无任务」——改为 @State 数组 + 显式刷新 + hilog 探针。
ForEach 直接遍历 TransferHub.all() 时，若宿主 builder 没有真正的状态依赖，
弹层不会重建（弹层是打开时绑定的 CustomBuilder）。改成把快照放进 @State，
刷新时给数组赋新值，ArkUI 才会重建。
"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TerminalPage.ets")
src = io.open(p, encoding="utf-8").read()
orig = src

# 1) 新增 @State xferTasks
old_state = "  /** F-25：任务区刷新滴答（递增即触发重建） */\n  @State xferTick: number = 0;"
new_state = ("  /** F-25：任务区刷新滴答（递增即触发重建） */\n  @State xferTick: number = 0;\n"
             "  /** F-25b：任务快照（@State 数组赋值才会触发重建；直接读静态类不会） */\n"
             "  @State xferTasks: XferTask[] = [];")
if old_state in src:
    src = src.replace(old_state, new_state, 1)

# 2) 刷新方法
old_fmt = "  private fmtB(n: number): string {"
new_fmt = ("""  /** F-25b：拉一次任务快照（刷新按钮与打开弹层时调用） */
  private refreshXfer(): void {
    this.xferTasks = TransferHub.all();
    hilog.info(0, TAG, 'xfer snapshot n=%{public}d tick=%{public}d',
      this.xferTasks.length, this.xferTick);
  }

  private fmtB(n: number): string {""")
if old_fmt in src:
    src = src.replace(old_fmt, new_fmt, 1)

# 3) ForEach 改用 @State 快照
old_fe = "      ForEach(TransferHub.all(), (it: XferTask) => {"
new_fe = "      ForEach(this.xferTasks, (it: XferTask) => {"
src = src.replace(old_fe, new_fe, 1)

old_empty = "      if (TransferHub.all().length === 0) {"
new_empty = "      if (this.xferTasks.length === 0) {"
src = src.replace(old_empty, new_empty, 1)

# 4) 刷新按钮：改为调用 refreshXfer()
old_btn = """        Text('\u5237\u65b0')
          .fontSize(12).fontColor('#8aa0b4')
          .width(52).height(32).textAlign(TextAlign.Center)
          .onClick(() => { this.xferTick = this.xferTick + 1; })"""
new_btn = """        Text('\u5237\u65b0')
          .fontSize(12).fontColor('#8aa0b4')
          .width(52).height(32).textAlign(TextAlign.Center)
          .onClick(() => {
            this.xferTick = this.xferTick + 1;
            this.refreshXfer();
          })"""
if old_btn in src:
    src = src.replace(old_btn, new_btn, 1)

# 5) 打开弹层时先拉一次快照
old_open = """    } else {
      this.sftpOverlayOpen = true;
    }"""
new_open = """    } else {
      this.refreshXfer();
      this.sftpOverlayOpen = true;
    }"""
if old_open in src:
    src = src.replace(old_open, new_open, 1)

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("changed:", src != orig)
