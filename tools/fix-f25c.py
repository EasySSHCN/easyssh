# -*- coding: utf-8 -*-
"""F-25c：任务区按钮点不动。
现象与 F-19/菜单项一致：Text/Button 的 onClick 在这类浮层里不触发，
而同页 Row.onClick 正常（btn2 改 Row 后 F-19 就 PASS 了）。
改法：把四个按钮 Text 包进 Row，onClick 挂到 Row 上，并给 40x36 的可点区。
"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TerminalPage.ets")
src = io.open(p, encoding="utf-8").read()
orig = src


def row_btn(label, color, w, onclick):
    return (f"""          Row() {{
            Text('{label}').fontSize(11).fontColor('{color}')
          }}
          .width({w}).height(36)
          .justifyContent(FlexAlign.Center)
          .onClick(() => {{ {onclick} }})""")


# 刷新
old_refresh = """        Text('\u5237\u65b0')
          .fontSize(12).fontColor('#8aa0b4')
          .width(52).height(32).textAlign(TextAlign.Center)
          .onClick(() => {
            this.xferTick = this.xferTick + 1;
            this.refreshXfer();
          })"""
new_refresh = """        Row() {
          Text('\u5237\u65b0').fontSize(12).fontColor('#8aa0b4')
        }
        .width(64).height(36)
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          this.xferTick = this.xferTick + 1;
          this.refreshXfer();
        })"""
if old_refresh in src:
    src = src.replace(old_refresh, new_refresh, 1)

# 暂停
old_pause = """            Text('\u6682\u505c').fontSize(11).fontColor('#fbbf24').width(44).height(30)
              .textAlign(TextAlign.Center)
              .onClick(() => { TransferHub.pause(it.id); this.xferTick = this.xferTick + 1; })"""
new_pause = """            Row() {
              Text('\u6682\u505c').fontSize(11).fontColor('#fbbf24')
            }
            .width(52).height(36).justifyContent(FlexAlign.Center)
            .onClick(() => { TransferHub.pause(it.id); this.refreshXfer(); })"""
if old_pause in src:
    src = src.replace(old_pause, new_pause, 1)

# 继续
old_resume = """            Text('\u7ee7\u7eed').fontSize(11).fontColor('#34d399').width(44).height(30)
              .textAlign(TextAlign.Center)
              .onClick(() => { TransferHub.resume(it.id); this.xferTick = this.xferTick + 1; })"""
new_resume = """            Row() {
              Text('\u7ee7\u7eed').fontSize(11).fontColor('#34d399')
            }
            .width(52).height(36).justifyContent(FlexAlign.Center)
            .onClick(() => { TransferHub.resume(it.id); this.refreshXfer(); })"""
if old_resume in src:
    src = src.replace(old_resume, new_resume, 1)

# 取消
old_cancel = """          Text('\u53d6\u6d88').fontSize(11).fontColor('#8aa0b4').width(44).height(30)
            .textAlign(TextAlign.Center)
            .onClick(() => { TransferHub.cancel(it.id); this.xferTick = this.xferTick + 1; })"""
new_cancel = """          Row() {
            Text('\u53d6\u6d88').fontSize(11).fontColor('#8aa0b4')
          }
          .width(52).height(36).justifyContent(FlexAlign.Center)
          .onClick(() => { TransferHub.cancel(it.id); this.refreshXfer(); })"""
if old_cancel in src:
    src = src.replace(old_cancel, new_cancel, 1)

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("changed:", src != orig)
