/* mobile.term · 可选输入框模式（§7 E10，Termius 式）：终端下方独立输入框（草稿/IME 友好）
 * + 发送按钮。草稿在组件内 @State 保存（未发送不丢失，IME 组合期安全）；发送后清空。
 * - onSend(text)：页面注入 text+'\r'（终端行结束语义）→ bridge.sendB64 → session.write()
 * - onClose()：切回直写 xterm 模式（页面同步 preferences 'term.inputMode'）
 * - 点击终端区收起输入框聚焦 WebView 的逻辑在页面手势层。
 */

@Component
export struct TermInputBar {
  @State draft: string = '';
  placeholder: string = '';
  sendLabel: string = '';
  onCloseTip: string = ''; // 切回直写按钮的可访问语义（UI 上仅显示符号 ⌨）
  onSend: (text: string) => void = (t: string) => {
  };
  onClose: () => void = () => {
  };

  private send(): void {
    const t = this.draft;
    if (t.length === 0) {
      return;
    }
    this.draft = '';
    this.onSend(t);
  }

  build() {
    Row({ space: 6 }) {
      Text('⌨')
        .fontSize(16)
        .fontColor('#fbbf24')
        .width(30)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.onClose();
        })

      TextInput({ text: this.draft, placeholder: this.placeholder })
        .fontSize(14)
        .fontColor('#e6eef5')
        .placeholderFont({ size: 12 })
        .backgroundColor('#101922')
        .borderColor('#22303d')
        .borderWidth(1)
        .borderRadius(8)
        .height(40)
        .layoutWeight(1)
        .enterKeyType(EnterKeyType.Send)
        .onChange((v: string) => {
          this.draft = v;
        })
        .onSubmit(() => {
          this.send();
        })

      Button(this.sendLabel)
        .fontSize(12)
        .height(40)
        .constraintSize({ minWidth: 64 })
        .backgroundColor('#123528')
        .borderColor('#1d5c41')
        .borderWidth(1)
        .fontColor('#34d399')
        .enabled(this.draft.length > 0)
        .onClick(() => {
          this.send();
        })
    }
    .width('100%')
    .height(50)
    .padding({ left: 8, right: 8 })
    .backgroundColor('#0d151d')
    .border({ width: { top: 1 }, color: { top: '#1b2833' } })
    .alignItems(VerticalAlign.Center)
  }
}
