/* 自测夹具：同 harmony-overlay-order-bug，但在 `if (` 上方标了 `// overlay-ok`（不是可编译页面）
 *
 * 期望：python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-whitelist
 *       → G1 = 0、白名单放行 1，退出码 0
 */

@Entry
@Component
struct OverlayOrderFixtureWhitelist {
  @State handoffOpen: boolean = false;

  @Builder
  handoffDialog() {
    Text('x')
  }

  build() {
    Stack() {
      // overlay-ok: 夹具——该层真机上已确认 hitTestBehavior 透传，弹层可点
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
