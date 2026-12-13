/* 自测夹具：F-38 情形① **修复前**的原样结构（不是可编译页面，只喂给 lint 做回归）
 *
 * 期望：python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-bug
 *       → G1 = 1（唯一命中），退出码 1
 * 说明：`Stack()` 第一个子节点就是弹层，其后是不透明全屏主列表（bg + width/height 100%）
 *       → 后绘制者抢命中，真机上点弹层内按钮 hilog 无行、点取消弹层不关。
 */

@Entry
@Component
struct OverlayOrderFixtureBug {
  @State handoffOpen: boolean = false;

  @Builder
  handoffDialog() {
    Text('x')
  }

  build() {
    Stack() {
      if (this.handoffOpen) {
        this.handoffDialog()
      }
      Column() {
        Text('main')
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#0d151d')
    }
    .width('100%')
    .height('100%')
  }
}
