/* mobile.term · 会话切换抽屉（§6.3 顶栏 ▾）：活跃会话卡片列表（名称/主机/延迟/状态点）
 * + 新建连接快捷位。多会话由 TabNav 层管理：页面注入 onSelect/onCreate 回调；
 * 单会话时列表仅自描述一条（点选回自身，无动作）。 */

import { TermSessionInfo, stateBadgeChar, stateDotColor } from './TermTypes';

@Component
export struct SessionDrawer {
  @Prop sessions: TermSessionInfo[] = [];
  @Prop currentId: string = '';
  /** 新建连接快捷位文案（页面 mt() 传入） */
  newConnLabel: string = '+ 新建连接';
  /** 延迟未知占位（'—'） */
  latencyDash: string = '—';
  /** 延迟单位后缀（'ms'） */
  latencyUnit: string = 'ms';
  onSelect: (id: string) => void = (id: string) => {
  };
  onCreate: () => void = () => {
  };

  private latencyText(s: TermSessionInfo): string {
    if (s.latencyMs < 0) {
      return this.latencyDash;
    }
    return `${s.latencyMs}${this.latencyUnit}`;
  }

  @Builder
  private sessionRow(s: TermSessionInfo) {
    Row({ space: 8 }) {
      Text(stateBadgeChar(s.state))
        .fontSize(13)
        .fontColor(stateDotColor(s.state))
        .width(20)
        .textAlign(TextAlign.Center)
      Column({ space: 1 }) {
        Text(s.name)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(s.id === this.currentId ? '#34d399' : '#e6eef5')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(`${s.host}:${s.port}`)
          .fontSize(11)
          .fontColor('#8aa0b4')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(this.latencyText(s))
        .fontSize(11)
        .fontColor(s.latencyMs >= 0 && s.state === 'connected' ? '#34d399' : '#5f7382')
        .width(44)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .height(56)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor(s.id === this.currentId ? '#123528' : '#101922')
    .border({ width: 1, color: s.id === this.currentId ? '#1d5c41' : '#22303d' })
    .onClick(() => {
      this.onSelect(s.id);
    })
  }

  build() {
    Column({ space: 8 }) {
      Text('⌄')
        .fontSize(12)
        .fontColor('#5f7382')
        .width('100%')
        .textAlign(TextAlign.Center)
        .height(18)

      Scroll() {
        Column({ space: 6 }) {
          ForEach(this.sessions, (s: TermSessionInfo) => {
            this.sessionRow(s)
          }, (s: TermSessionInfo) => s.id)

          // 新建连接快捷位
          Row({ space: 8 }) {
            Text('+').fontSize(15).fontColor('#34d399').width(20).textAlign(TextAlign.Center)
            Text(this.newConnLabel)
              .fontSize(13)
              .fontColor('#34d399')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .height(46)
          .padding({ left: 12, right: 12 })
          .borderRadius(10)
          .backgroundColor('#0d151d')
          .border({ width: 1, color: '#1d5c41', style: BorderStyle.Dashed })
          .onClick(() => {
            this.onCreate();
          })
        }
        .width('100%')
      }
      .width('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .constraintSize({ maxHeight: 320 })
    }
    .width('88%')
    .padding(10)
    .borderRadius(12)
    .backgroundColor('#0d151d')
    .border({ width: 1, color: '#22303d' })
    .shadow({ radius: 16, color: 'rgba(0,0,0,0.55)', offsetY: 4 })
  }
}
