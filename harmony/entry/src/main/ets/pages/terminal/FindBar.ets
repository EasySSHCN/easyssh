/* mobile.term · 查找条（§6.3 顶栏搜索图标展开）。
 * - WebView 内无 search addon（rawfile 未打包 addon-search.js 且禁改 rawfile），
 *   查找由页面 evaluateJavaScript 注入 DOM 扫描实现（.xterm-rows 文本匹配 +
 *   term.scrollToLine 定位），本组件只承载 UI：输入框 + 上/下导航 + n/m 计数 + 关闭。
 * - onQuery 每字符回调（页面侧 250ms 节流）；onNav(dir) dir=+1/-1。
 * - 计数 total/current 由页面经 javaScriptProxy 桥回传更新。
 */

@Component
export struct TermFindBar {
  @State query: string = '';
  @Prop total: number = 0;
  @Prop current: number = 0;
  placeholder: string = '';
  onQuery: (q: string) => void = (q: string) => {
  };
  onNav: (dir: number) => void = (d: number) => {
  };
  onClose: () => void = () => {
  };

  build() {
    Row({ space: 6 }) {
      Text('⌕')
        .fontSize(15)
        .fontColor('#34d399')
        .width(26)
        .textAlign(TextAlign.Center)

      TextInput({ text: this.query, placeholder: this.placeholder })
        .fontSize(13)
        .fontColor('#e6eef5')
        .placeholderFont({ size: 12 })
        .backgroundColor('#101922')
        .borderColor('#22303d')
        .borderWidth(1)
        .borderRadius(8)
        .height(36)
        .layoutWeight(1)
        .onChange((v: string) => {
          this.query = v;
          this.onQuery(v);
        })

      Text(`${this.current}/${this.total}`)
        .fontSize(11)
        .fontColor(this.total > 0 ? '#34d399' : '#5f7382')
        .width(48)
        .textAlign(TextAlign.Center)

      Text('↑')
        .fontSize(15)
        .fontColor('#8aa0b4')
        .width(32)
        .height(36)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.onNav(-1);
        })

      Text('↓')
        .fontSize(15)
        .fontColor('#8aa0b4')
        .width(32)
        .height(36)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.onNav(1);
        })

      Text('✕')
        .fontSize(13)
        .fontColor('#8aa0b4')
        .width(30)
        .height(36)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.onClose();
        })
    }
    .width('100%')
    .height(44)
    .padding({ left: 8, right: 8 })
    .backgroundColor('#0d151d')
    .border({ width: { bottom: 1 }, color: { bottom: '#1b2833' } })
    .alignItems(VerticalAlign.Center)
  }
}
