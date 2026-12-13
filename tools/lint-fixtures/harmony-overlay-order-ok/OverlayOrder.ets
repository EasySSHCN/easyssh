/* 自测夹具：两种**正解**写法（不是可编译页面，只喂给 lint 做回归）
 *
 * 期望：python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-ok
 *       → G1 = 0，退出码 0（两条都不许报）
 * - 方案 A：弹层走 bindContentCover 挂到入口控件，Stack 里没有弹层子节点；
 * - 方案 B：`if` 块移到 Stack 最后一个子节点。
 */

@Entry
@Component
struct OverlayOrderFixtureOkB {
  @State handoffOpen: boolean = false;

  @Builder
  handoffDialog() {
    Text('x')
  }

  build() {
    Stack() {
      Column() {
        Text('main')
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#0d151d')

      if (this.handoffOpen) {
        this.handoffDialog()
      }
    }
    .width('100%')
    .height('100%')
  }
}

@Entry
@Component
struct OverlayOrderFixtureOkA {
  @State handoffOpen: boolean = false;

  @Builder
  handoffDialogContent() {
    Text('x')
  }

  build() {
    Stack() {
      Column() {
        Row() {
          Text('⛶')
        }
        .width(34).height(36)
        .onClick(() => { this.handoffOpen = true; })
        .bindContentCover($$this.handoffOpen, this.handoffDialogContent(),
          { modalTransition: ModalTransition.DEFAULT })
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#0d151d')
    }
    .width('100%')
    .height('100%')
  }
}
