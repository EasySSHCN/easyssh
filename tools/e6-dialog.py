# -*- coding: utf-8 -*-
"""E6：补 dialog builder + 渲染 + BusinessError 导入。"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\HostList.ets")
src = io.open(p, encoding="utf-8").read()
orig = src

# 1) BusinessError 导入
if "BusinessError" not in src:
    src = src.replace("import { scanBarcode } from '@kit.ScanKit';",
                      "import { scanBarcode } from '@kit.ScanKit';\nimport { BusinessError } from '@kit.BasicServicesKit';", 1)

# 2) 在 build() 之前插入 dialog builder
builder = """
  /** E6 扫码接力弹层：扫码（ScanKit）/ 粘贴 URI → 预览 → 保存并进入编辑 */
  @Builder
  handoffDialog() {
    Column() {
      Blank()
      Column({ space: 8 }) {
        Row({ space: 6 }) {
          Text('扫码接力')
            .fontSize(15).fontWeight(FontWeight.Bold).fontColor(AppTheme.c('text-primary'))
            .maxLines(1).layoutWeight(1)
          Text('✕')
            .fontSize(16).fontColor(AppTheme.c('text-secondary'))
            .width(40).height(40).textAlign(TextAlign.Center)
            .onClick(() => { this.handoffOpen = false; })
        }
        .width('100%').padding({ left: 16, right: 8, top: 8 })

        Text('用桌面端「扫码接力」生成的二维码，或粘贴 easyssh://handoff?... 链接')
          .fontSize(12).fontColor(AppTheme.c('text-secondary'))
          .maxLines(2)
          .width('100%').padding({ left: 16, right: 16 })

        Row({ space: 8 }) {
          Row() {
            Text('扫码').fontSize(13).fontColor('#FFFFFF')
          }
          .layoutWeight(1).height(40).borderRadius(10)
          .backgroundColor(AppTheme.c('accent-strong'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => { this.scanHandoff(); })

          Row() {
            Text('粘贴解析').fontSize(13).fontColor(AppTheme.c('text-primary'))
          }
          .layoutWeight(1).height(40).borderRadius(10)
          .backgroundColor(AppTheme.c('bg-elevated'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => { this.applyHandoff(this.handoffText); })
        }
        .width('100%').padding({ left: 16, right: 16 })

        TextArea({ text: this.handoffText, placeholder: 'easyssh://handoff?host=…&port=…&user=…' })
          .height(84).fontSize(12)
          .backgroundColor(AppTheme.c('bg-primary')).fontColor(AppTheme.c('text-primary'))
          .onChange((v: string) => { this.handoffText = v; })
          .width('100%').padding({ left: 16, right: 16 })

        if (this.handoffHost.length > 0) {
          Text(`${this.handoffName}  ${this.handoffUser}@${this.handoffHost}:${this.handoffPort}`)
            .fontSize(13).fontColor(AppTheme.c('accent'))
            .maxLines(1)
            .width('100%').padding({ left: 16, right: 16 })
          if (this.handoffFp.length > 0) {
            Text(`指纹 ${this.handoffFp}`)
              .fontSize(11).fontColor(AppTheme.c('text-secondary'))
              .maxLines(1)
              .width('100%').padding({ left: 16, right: 16 })
          }
        }
        if (this.handoffMsg.length > 0) {
          Text(this.handoffMsg)
            .fontSize(12).fontColor(this.handoffMsg.startsWith('✘') ? '#f87171' : '#34d399')
            .maxLines(2)
            .width('100%').padding({ left: 16, right: 16 })
        }

        Row({ space: 8 }) {
          Row() {
            Text('取消').fontSize(13).fontColor(AppTheme.c('text-secondary'))
          }
          .layoutWeight(1).height(42).borderRadius(10)
          .backgroundColor(AppTheme.c('bg-elevated'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => { this.handoffOpen = false; })

          Row() {
            Text('保存并连接').fontSize(13).fontColor('#FFFFFF')
          }
          .layoutWeight(1).height(42).borderRadius(10)
          .backgroundColor(AppTheme.c('accent-strong'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => { this.saveHandoff(); })
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 16 })
      }
      .width('92%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(14)
      .padding({ bottom: 8 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%').height('100%')
    .backgroundColor('rgba(2,6,23,0.6)')
    .onClick(() => { this.handoffOpen = false; })
  }

"""
anchor = "  build() {"
if anchor in src and "handoffDialog() {" not in src:
    src = src.replace(anchor, builder + anchor, 1)

# 3) build() 内渲染：在 Stack 的第一个 ) 之后插 —— 用 Column 结束处更稳；改为在 build 内 Column 之前插入
old_head = """  build() {
    Stack() {
      Column() {"""
new_head = """  build() {
    Stack() {
      if (this.handoffOpen) {
        this.handoffDialog()
      }
      Column() {"""
if old_head in src:
    src = src.replace(old_head, new_head, 1)

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("changed:", src != orig)
