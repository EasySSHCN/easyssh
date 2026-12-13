/* mobile.term · 快捷命令 chips 行（§6.3，Windows quickbar 移动化）。
 * - 横向滚动 chips（用户自定义文本，天然兼容 en/ko 长度差异 §5.5）
 * - 点击 chip → onRun(command)（页面注入 command+'\r'，走 bridge.sendB64 数据面）
 * - 长按 chip → onManage（管理面板入口）；行首开关可整体收起（页面 preferences 记忆）
 * - 数据由页面从 preferences 'term.quickCmds' 载入（字段 label+command，兼容 Windows quickbar 语义）
 */

import { QuickCmd } from './TermTypes';

const CHIP_BG: string = '#101922';
const CHIP_BORDER: string = '#22303d';
const CHIP_FG: string = '#8aa0b4';
const HI: string = '#34d399';

@Component
export struct QuickChips {
  @Prop chips: QuickCmd[] = [];
  @Prop collapsed: boolean = false;
  /** 整体收起时的条目标签（页面 mt() 传入，en 下 'Quick commands' 较长 → ellipsis） */
  titleLabel: string = '';
  onRun: (command: string) => void = (c: string) => {
  };
  onManage: () => void = () => {
  };
  onToggle: () => void = () => {
  };

  build() {
    if (this.collapsed) {
      Row({ space: 6 }) {
        Text('▸').fontSize(12).fontColor(HI).width(18)
        Text(this.titleLabel)
          .fontSize(11)
          .fontColor(CHIP_FG)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .height(26)
      .padding({ left: 8, right: 8 })
      .backgroundColor('#0d151d')
      .border({ width: { top: 1 }, color: { top: '#1b2833' } })
      .onClick(() => {
        this.onToggle();
      })
    } else {
      Row({ space: 6 }) {
        Text('▾')
          .fontSize(12)
          .fontColor(HI)
          .width(18)
          .onClick(() => {
            this.onToggle();
          })

        Scroll() {
          Row({ space: 6 }) {
            /* §6.3：默认只显示前 5 条，更多条目经行尾 ▸ 进管理面板（避免吞掉终端可视高度） */
            ForEach(this.chips.slice(0, 5), (c: QuickCmd) => {
              Button(c.label)
                .fontSize(11)
                .fontColor(CHIP_FG)
                .backgroundColor(CHIP_BG)
                .borderColor(CHIP_BORDER)
                .borderWidth(1)
                .height(30)
                .constraintSize({ maxWidth: 180 })
                .padding({ left: 10, right: 10 })
                .onClick(() => {
                  this.onRun(c.command);
                })
                .gesture(LongPressGesture({ duration: 450 })
                  .onAction(() => {
                    this.onManage();
                  }))
            }, (c: QuickCmd) => `${c.label}:${c.command}`)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .layoutWeight(1)

        Text('▸')
          .fontSize(13)
          .fontColor(HI)
          .width(22)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.onManage();
          })
      }
      .width('100%')
      .height(38)
      .padding({ left: 8, right: 8 })
      .backgroundColor('#0d151d')
      .border({ width: { top: 1 }, color: { top: '#1b2833' } })
      .alignItems(VerticalAlign.Center)
    }
  }
}
