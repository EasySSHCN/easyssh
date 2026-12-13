/* mobile.term · 终端页 UI 层共享类型与静态资产（皮肤五套 / 字号档 / 会话模型 / chips 模型）。
 *
 * 本文件只承载 UI 层类型与常量，不触碰数据面（NTermBridge/russh 链路在 pages/TerminalPage.ets）。
 * 皮肤 = xterm theme JSON（经 window.__ntermTerm.options.theme 注入 WebView，见 TerminalPage hook）。
 * 字号：xterm fontSize 12~24（§6.3 双指捏合档位），preferences 持久化键由页面维护。
 */

/** 会话连接状态（会话抽屉状态点语义，§6.3 状态语言） */
export type TermConnState = 'connected' | 'reconnecting' | 'closed' | 'fingerprint';

/** 会话抽象：单会话页面自描述；多会话由 TabNav 层注入（switchSession 回调接口的数据模型） */
export interface TermSessionInfo {
  id: string;
  name: string;
  host: string;
  port: number;
  latencyMs: number; // -1 = 未知（单会话 POC 无延迟采样）
  state: TermConnState;
}

/** 快捷命令（字段兼容 Windows quickbar 语义：label+command） */
export interface QuickCmd {
  label: string;
  command: string;
}

/** 终端皮肤（xterm theme 注入 JSON） */
export interface TermSkin {
  key: string;
  theme: Record<string, string>;
}

/** 字号档位（双指捏合 12~24，§7 E2） */
export const FONT_MIN: number = 12;
export const FONT_MAX: number = 24;
export const FONT_DEFAULT: number = 14;

/* ---------- 五套皮肤（同 Windows 五套：Dracula/纯黑/Solarized/浅色/Matrix） ---------- */

const DRACULA: Record<string, string> = {
  'background': '#282a36', 'foreground': '#f8f8f2', 'cursor': '#f8f8f0', 'cursorAccent': '#282a36',
  'selectionBackground': '#44475a', 'selectionForeground': '#f8f8f2',
  'black': '#21222c', 'red': '#ff5555', 'green': '#50fa7b', 'yellow': '#f1fa8c',
  'blue': '#bd93f9', 'magenta': '#ff79c6', 'cyan': '#8be9fd', 'white': '#f8f8f2',
  'brightBlack': '#6272a4', 'brightRed': '#ff6e6e', 'brightGreen': '#69ff94', 'brightYellow': '#ffffa5',
  'brightBlue': '#d6acff', 'brightMagenta': '#ff92df', 'brightCyan': '#a4ffff', 'brightWhite': '#ffffff'
};

const PURE_BLACK: Record<string, string> = {
  'background': '#000000', 'foreground': '#e6e6e6', 'cursor': '#34d399', 'cursorAccent': '#000000',
  'selectionBackground': '#123528', 'selectionForeground': '#e6e6e6',
  'black': '#101922', 'red': '#f87171', 'green': '#34d399', 'yellow': '#fbbf24',
  'blue': '#60a5fa', 'magenta': '#c084fc', 'cyan': '#22d3ee', 'white': '#e6e6e6',
  'brightBlack': '#5f7382', 'brightRed': '#fca5a5', 'brightGreen': '#6ee7b7', 'brightYellow': '#fde68a',
  'brightBlue': '#93c5fd', 'brightMagenta': '#d8b4fe', 'brightCyan': '#67e8f9', 'brightWhite': '#ffffff'
};

const SOLARIZED: Record<string, string> = {
  'background': '#002b36', 'foreground': '#839496', 'cursor': '#93a1a1', 'cursorAccent': '#002b36',
  'selectionBackground': '#073642', 'selectionForeground': '#eee8d5',
  'black': '#073642', 'red': '#dc322f', 'green': '#859900', 'yellow': '#b58900',
  'blue': '#268bd2', 'magenta': '#d33682', 'cyan': '#2aa198', 'white': '#eee8d5',
  'brightBlack': '#586e75', 'brightRed': '#cb4b16', 'brightGreen': '#586e75', 'brightYellow': '#657b83',
  'brightBlue': '#839496', 'brightMagenta': '#6c71c4', 'brightCyan': '#93a1a1', 'brightWhite': '#fdf6e3'
};

const LIGHT: Record<string, string> = {
  'background': '#f1f5f9', 'foreground': '#0f172a', 'cursor': '#059669', 'cursorAccent': '#f1f5f9',
  'selectionBackground': '#d1fae5', 'selectionForeground': '#0f172a',
  'black': '#0f172a', 'red': '#dc2626', 'green': '#059669', 'yellow': '#b45309',
  'blue': '#2563eb', 'magenta': '#7c3aed', 'cyan': '#0891b2', 'white': '#64748b',
  'brightBlack': '#475569', 'brightRed': '#ef4444', 'brightGreen': '#10b981', 'brightYellow': '#f59e0b',
  'brightBlue': '#3b82f6', 'brightMagenta': '#8b5cf6', 'brightCyan': '#06b6d4', 'brightWhite': '#0f172a'
};

const MATRIX: Record<string, string> = {
  'background': '#000f00', 'foreground': '#00ff41', 'cursor': '#00ff41', 'cursorAccent': '#000f00',
  'selectionBackground': '#003b00', 'selectionForeground': '#00ff41',
  'black': '#002200', 'red': '#00cc33', 'green': '#00ff41', 'yellow': '#33ff66',
  'blue': '#00aa2e', 'magenta': '#55ff88', 'cyan': '#22dd55', 'white': '#99ffbb',
  'brightBlack': '#004400', 'brightRed': '#22ee44', 'brightGreen': '#66ff99', 'brightYellow': '#88ffbb',
  'brightBlue': '#33cc55', 'brightMagenta': '#77ffaa', 'brightCyan': '#44dd66', 'brightWhite': '#ccffdd'
};

export const TERM_SKINS: TermSkin[] = [
  { 'key': 'dracula', theme: DRACULA },
  { 'key': 'black', theme: PURE_BLACK },
  { 'key': 'solarized', theme: SOLARIZED },
  { 'key': 'light', theme: LIGHT },
  { 'key': 'matrix', theme: MATRIX }
];

export function skinByKey(key: string): TermSkin | null {
  for (const s of TERM_SKINS) {
    if (s.key === key) {
      return s;
    }
  }
  return null;
}

/** 状态点颜色（●绿 / ◐黄 / ○灰 / ▲红，§6.3 状态语言） */
export function stateDotColor(s: TermConnState): string {
  if (s === 'connected') {
    return '#34d399';
  }
  if (s === 'reconnecting') {
    return '#fbbf24';
  }
  if (s === 'fingerprint') {
    return '#f87171';
  }
  return '#5f7382';
}

/** 会话状态徽章符号（符号键不受 i18n 影响，§5.5） */
export function stateBadgeChar(s: TermConnState): string {
  if (s === 'connected') {
    return '●';
  }
  if (s === 'reconnecting') {
    return '◐';
  }
  if (s === 'fingerprint') {
    return '▲';
  }
  return '○';
}
