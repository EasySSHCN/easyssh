/* mobile.term · 辅助键盘条（§7 E1，设计 §6.3）。
 *
 * 第一页固定行：Esc / Tab / Ctrl / Alt / Shift / ↑↓←→ / | - ~ / PgUp / PgDn
 * 第二页（键条左右滑切换）：F1-F12 / Ctrl+C / Ctrl+V / Ctrl+Z / Home / End
 * 交互语义：
 * - Shift 单击 = 高亮等待下一次组合（一次性修饰）；Ctrl 单击 = 一次性修饰，长按 400ms = 粘滞
 *   （跨组合持续生效，再次单击解除）；Alt 同 Ctrl 单击语义（无粘滞）。
 * - 组合编码（xterm/VT 约定，\x1b 系控制序列）：
 *   · 方向键 + 修饰 → CSI 1;<m> A/B/C/D，m = 1 + shift(1) + alt(2) + ctrl(4)，m==1 时省略
 *   · Tab + Shift → ESC [ Z；PgUp/PgDn + 修饰 → CSI 5/6;<m> ~
 *   · Ctrl + 可见字母 → 控制字符（C-\x03 等）；Alt + 任意 → ESC 前缀
 * - 注入链路：onSeq(seq) → 页面 bridge.sendB64(base64(seq)) → session.write()
 *   （与 xterm 键盘 onData 的终态一致，数据面零新增路径）。
 * - 符号键 label（| - ~ 等）为字面符号，不参与 i18n（§5.5 符号优先界面）。
 */

interface ExtraKeyDef {
  label: string;
  base: string;
  isMod: boolean;
  modName: string; // 'ctrl' | 'alt' | 'shift' | ''
}

const PAGE1: ExtraKeyDef[] = [
  { label: 'Esc', base: '\x1b', isMod: false, modName: '' },
  { label: 'Tab', base: '\t', isMod: false, modName: '' },
  { label: 'Ctrl', base: '', isMod: true, modName: 'ctrl' },
  { label: 'Alt', base: '', isMod: true, modName: 'alt' },
  { label: 'Shift', base: '', isMod: true, modName: 'shift' },
  { label: '↑', base: '\x1b[A', isMod: false, modName: '' },
  { label: '↓', base: '\x1b[B', isMod: false, modName: '' },
  { label: '←', base: '\x1b[D', isMod: false, modName: '' },
  { label: '→', base: '\x1b[C', isMod: false, modName: '' },
  { label: '|', base: '|', isMod: false, modName: '' },
  { label: '-', base: '-', isMod: false, modName: '' },
  { label: '~', base: '~', isMod: false, modName: '' },
  { label: 'PgUp', base: '\x1b[5~', isMod: false, modName: '' },
  { label: 'PgDn', base: '\x1b[6~', isMod: false, modName: '' }
];

const F_KEYS: string[] = [
  '\x1bOP', '\x1bOQ', '\x1bOR', '\x1bOS',
  '\x1b[15~', '\x1b[17~', '\x1b[18~', '\x1b[19~',
  '\x1b[20~', '\x1b[21~', '\x1b[23~', '\x1b[24~'
];

const PAGE2: ExtraKeyDef[] = [
  { label: 'F1', base: F_KEYS[0], isMod: false, modName: '' },
  { label: 'F2', base: F_KEYS[1], isMod: false, modName: '' },
  { label: 'F3', base: F_KEYS[2], isMod: false, modName: '' },
  { label: 'F4', base: F_KEYS[3], isMod: false, modName: '' },
  { label: 'F5', base: F_KEYS[4], isMod: false, modName: '' },
  { label: 'F6', base: F_KEYS[5], isMod: false, modName: '' },
  { label: 'F7', base: F_KEYS[6], isMod: false, modName: '' },
  { label: 'F8', base: F_KEYS[7], isMod: false, modName: '' },
  { label: 'F9', base: F_KEYS[8], isMod: false, modName: '' },
  { label: 'F10', base: F_KEYS[9], isMod: false, modName: '' },
  { label: 'F11', base: F_KEYS[10], isMod: false, modName: '' },
  { label: 'F12', base: F_KEYS[11], isMod: false, modName: '' },
  { label: 'C-C', base: '\x03', isMod: false, modName: '' },
  { label: 'C-V', base: '\x16', isMod: false, modName: '' },
  { label: 'C-Z', base: '\x1a', isMod: false, modName: '' },
  { label: 'Home', base: '\x1b[H', isMod: false, modName: '' },
  { label: 'End', base: '\x1b[F', isMod: false, modName: '' }
];

const KEY_BG: string = '#101922';
const KEY_BG_HI: string = '#123528';
const KEY_BORDER: string = '#22303d';
const KEY_BORDER_HI: string = '#1d5c41';
const KEY_FG: string = '#8aa0b4';
const KEY_FG_HI: string = '#34d399';
const MOD_BG: string = '#16202c';

/** xterm CSI 修饰码：1 + shift(1) + alt(2) + ctrl(4) */
function csiMod(shift: boolean, alt: boolean, ctrl: boolean): number {
  let m: number = 1;
  if (shift) {
    m += 1;
  }
  if (alt) {
    m += 2;
  }
  if (ctrl) {
    m += 4;
  }
  return m;
}

@Component
export struct ExtraKeysBar {
  /** 序列注入回调（页面接线 bridge.sendB64） */
  onSeq: (seq: string) => void = (s: string) => {
  };
  /** 是否可交互（断开态仍允许注入进缓冲，保持 true；预留开关） */
  @Prop barEnabled: boolean = true; // hm-int 改名：enabled 与 CustomComponent 基类方法冲突
  @State pageNo: number = 0; // 0 = 第一页（符号/方向），1 = 第二页（F1-F12）
  @State shiftOn: boolean = false;
  @State ctrlLatch: boolean = false;   // Ctrl 一次性
  @State ctrlSticky: boolean = false;  // Ctrl 粘滞（长按）
  @State altOn: boolean = false;

  private hasShift(): boolean {
    return this.shiftOn;
  }

  private hasCtrl(): boolean {
    return this.ctrlLatch || this.ctrlSticky;
  }

  private hasAlt(): boolean {
    return this.altOn;
  }

  private tapMod(modName: string): void {
    if (modName === 'ctrl') {
      if (this.ctrlSticky) {
        this.ctrlSticky = false; // 粘滞中单击 = 解除
      } else {
        this.ctrlLatch = !this.ctrlLatch;
      }
    } else if (modName === 'alt') {
      this.altOn = !this.altOn;
    } else if (modName === 'shift') {
      this.shiftOn = !this.shiftOn;
    }
  }

  private isArrowSeq(base: string): boolean {
    // '\x1b[A' 等四字符 CSI 终端键
    return base.length === 4 && base.startsWith('\x1b[') &&
      (base.endsWith('A') || base.endsWith('B') || base.endsWith('C') || base.endsWith('D'));
  }

  private isPageSeq(base: string): boolean {
    return base === '\x1b[5~' || base === '\x1b[6~';
  }

  private sendKey(k: ExtraKeyDef): void {
    if (k.isMod) {
      this.tapMod(k.modName);
      return;
    }
    const shift = this.hasShift();
    const ctrl = this.hasCtrl();
    const alt = this.hasAlt();
    let seq = k.base;
    if (shift || ctrl || alt) {
      if (this.isArrowSeq(k.base)) {
        const m = csiMod(shift, alt, ctrl);
        seq = '\x1b[1' + (m > 1 ? `;${m}` : '') + k.base.charAt(3);
      } else if (this.isPageSeq(k.base)) {
        const m = csiMod(shift, alt, ctrl);
        seq = k.base.substring(0, 3) + (m > 1 ? `;${m}` : '') + '~';
      } else if (k.base === '\t' && shift && !ctrl && !alt) {
        seq = '\x1b[Z'; // BackTab
      } else {
        // 可见字符：Ctrl+字母 → 控制字符；Alt → ESC 前缀
        if (ctrl && k.base.length === 1 && /[a-z]/i.test(k.base)) {
          const upper = k.base.toUpperCase();
          seq = String.fromCharCode(upper.charCodeAt(0) - 0x40);
        }
        if (alt) {
          seq = '\x1b' + seq;
        }
      }
    }
    this.onSeq(seq);
    // 一次性修饰消费；粘滞 Ctrl 保留
    this.shiftOn = false;
    this.altOn = false;
    this.ctrlLatch = false;
  }

  private modHi(modName: string): boolean {
    if (modName === 'ctrl') {
      return this.ctrlSticky || this.ctrlLatch;
    }
    if (modName === 'alt') {
      return this.altOn;
    }
    if (modName === 'shift') {
      return this.shiftOn;
    }
    return false;
  }

  @Builder
  keyBtn(k: ExtraKeyDef) {
    if (k.modName === 'ctrl') {
      // Ctrl：单击一次性 / 长按 400ms 粘滞切换
      Button(k.label)
        .fontSize(11)
        .fontColor(this.modHi('ctrl') ? KEY_FG_HI : KEY_FG)
        .height(44)
        .constraintSize({ minWidth: 40 })
        .padding({ left: 8, right: 8 })
        .backgroundColor(this.modHi('ctrl') ? KEY_BG_HI : MOD_BG)
        .borderColor(this.modHi('ctrl') ? KEY_BORDER_HI : KEY_BORDER)
        .borderWidth(1)
        .onClick(() => {
          if (!this.barEnabled) {
            return;
          }
          this.sendKey(k);
        })
        .gesture(LongPressGesture({ duration: 400 })
          .onAction(() => {
            if (!this.barEnabled) {
              return;
            }
            this.ctrlLatch = false;
            this.ctrlSticky = !this.ctrlSticky; // 长按粘滞切换
          }))
    } else {
      Button(k.label)
        .fontSize(k.label.length > 2 ? 11 : 13)
        .fontColor(this.modHi(k.modName) ? KEY_FG_HI : KEY_FG)
        .height(44)
        .constraintSize({ minWidth: 40 })
        .padding({ left: 8, right: 8 })
        .backgroundColor(k.isMod ? (this.modHi(k.modName) ? KEY_BG_HI : MOD_BG) : KEY_BG)
        .borderColor(this.modHi(k.modName) ? KEY_BORDER_HI : KEY_BORDER)
        .borderWidth(1)
        .onClick(() => {
          if (!this.barEnabled) {
            return;
          }
          this.sendKey(k);
        })
    }
  }

  build() {
    Column({ space: 3 }) {
      Row({ space: 4 }) {
        ForEach(this.pageNo === 0 ? PAGE1 : PAGE2, (k: ExtraKeyDef) => {
          this.keyBtn(k)
        }, (k: ExtraKeyDef) => `${this.pageNo}:${k.label}`)
      }
      .width('100%')
      .gesture(PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 36 })
        .onActionEnd((e: GestureEvent) => {
          if (e.offsetX < -36 && this.pageNo === 0) {
            this.pageNo = 1;
          } else if (e.offsetX > 36 && this.pageNo === 1) {
            this.pageNo = 0;
          }
        }))

      Row({ space: 4 }) {
        // 页指示 + 粘滞提示（符号，不 i18n）
        Text(this.pageNo === 0 ? '•‥' : '‥•').fontSize(10).fontColor(KEY_FG)
        if (this.ctrlSticky) {
          Text('CTRL·').fontSize(10).fontColor(KEY_FG_HI)
        }
        Blank()
        Text(this.pageNo === 0 ? '→' : '←').fontSize(10).fontColor(KEY_FG)
      }
      .width('100%')
      .height(16)
    }
    .width('100%')
    .padding({ left: 6, right: 6, top: 4, bottom: 4 })
    .backgroundColor('#0d151d')
    .border({ width: { top: 1 }, color: { top: '#1b2833' } })
  }
}
