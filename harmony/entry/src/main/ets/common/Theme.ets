/* EasySSH 移动端设计令牌（docs/mobile-ui-design.md §5.2 / §5.3）。
 *
 * 双主题分档主色（硬约束，与 Windows 端同源）：
 * - 暗色（默认）accent=#10B981（Emerald-500 亮档）
 * - 浅色 accent=#059669（Emerald-600 深档）
 * token key 与方案 §5.2 表格同名：accent / accent-strong / accent-text / focus-ring /
 * success / warning / danger / info / bg-primary / bg-secondary / bg-elevated /
 * text-primary / text-secondary / text-muted / term-bg（终端恒深底，两档独立预置）。
 *
 * 模式管理：
 * - 持久化：gateway_cfg preferences（与 ConfigPage 同文件，key ui.themeMode）；
 * - 运行态：AppStorage 'appThemeMode' 广播，组件 @StorageProp 订阅即响应式换肤；
 * - 回调：AppTheme.listen()/unlisten() 提供给非 UI 逻辑（可选）。
 *
 * focus-ring 的 rgba 值转 ARGB：暗 rgba(52,211,153,.55)→#8C34D399；
 * 浅 rgba(5,150,105,.45)→#73059669。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/** 主题模式（数值化便于 AppStorage/preferences 存取） */
export enum ThemeMode {
  Dark = 0,
  Light = 1
}

type TokenMap = Record<string, string>;

const PREF_NAME: string = 'gateway_cfg';
const PREF_KEY_MODE: string = 'ui.themeMode';
/** AppStorage 广播键：组件 @StorageProp('appThemeMode') 订阅 */
export const THEME_MODE_STORAGE_KEY: string = 'appThemeMode';

/** §5.2 暗色 token（默认主题） */
const DARK_TOKENS: TokenMap = {
  'accent': '#10B981',
  'accent-strong': '#059669',
  'accent-text': '#34D399',
  'focus-ring': '#8C34D399',
  'success': '#34D399',
  'warning': '#FBBF24',
  'danger': '#F87171',
  'info': '#60A5FA',
  'bg-primary': '#0B1120',
  'bg-secondary': '#0F172A',
  'bg-elevated': '#1E293B',
  'text-primary': '#E2E8F0',
  'text-secondary': '#94A3B8',
  'text-muted': '#64748B',
  'term-bg': '#0B1120'
};

/** §5.2 浅色 token */
const LIGHT_TOKENS: TokenMap = {
  'accent': '#059669',
  'accent-strong': '#059669',
  'accent-text': '#047857',
  'focus-ring': '#73059669',
  'success': '#059669',
  'warning': '#B45309',
  'danger': '#DC2626',
  'info': '#2563EB',
  'bg-primary': '#F8FAFC',
  'bg-secondary': '#F1F5F9',
  'bg-elevated': '#FFFFFF',
  'text-primary': '#0F172A',
  'text-secondary': '#475569',
  'text-muted': '#94A3B8',
  'term-bg': '#0F172A'
};

/** §5.3 尺寸规格（vp；key 与方案同名，pill-radius 999 为胶囊语义） */
const SIZE_TOKENS: Record<string, number> = {
  'target-min': 44,
  'btn-primary-h': 48,
  'tab-h': 56,
  'card-radius': 12,
  'btn-radius': 10,
  'pill-radius': 999,
  'card-min-h': 64,
  'tag-bar-w': 3
};

/** §5.3 六色标签盘（与 Windows 端完全一致：蓝/绿/黄/红/紫/青） */
const TAG_COLORS: string[] = ['#89B4FA', '#A6E3A1', '#F9E2AF', '#F38BA8', '#CBA6F7', '#94E2D5'];

/** §5.3 动效时长（ms）与曲线 */
export const DUR_FAST: number = 120;
export const DUR_BASE: number = 200;
export const DUR_SLOW: number = 320;
/** cubic-bezier(0.2,0,0,1) 对应 ArkUI 内置曲线 */
export const MOTION_CURVE: Curve = Curve.Friction;

type ModeListener = (m: ThemeMode) => void;

export class AppTheme {
  private static mode: ThemeMode = ThemeMode.Dark;
  private static ctx: common.Context | null = null;
  private static listeners: ModeListener[] = [];

  /** EntryAbility.onCreate 调用：读持久化模式并写入 AppStorage 广播（失败回落暗色） */
  static init(ctx: common.Context): void {
    AppTheme.ctx = ctx;
    try {
      const p = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
      const saved = p.getSync(PREF_KEY_MODE, Number(ThemeMode.Dark)) as number;
      AppTheme.mode = saved === Number(ThemeMode.Light) ? ThemeMode.Light : ThemeMode.Dark;
    } catch (e) {
      AppTheme.mode = ThemeMode.Dark;
    }
    AppStorage.setOrCreate(THEME_MODE_STORAGE_KEY, Number(AppTheme.mode));
  }

  static getMode(): ThemeMode {
    return AppTheme.mode;
  }

  static isDark(): boolean {
    return AppTheme.mode === ThemeMode.Dark;
  }

  /** 切换主题：内存 + AppStorage 广播 + preferences 持久化 + 监听回调（立即生效不重启） */
  static setMode(m: ThemeMode): void {
    if (AppTheme.mode === m) {
      return;
    }
    AppTheme.mode = m;
    AppStorage.setOrCreate(THEME_MODE_STORAGE_KEY, Number(m));
    try {
      if (AppTheme.ctx !== null) {
        const p = preferences.getPreferencesSync(AppTheme.ctx, { name: PREF_NAME });
        p.putSync(PREF_KEY_MODE, Number(m));
        p.flush();
      }
    } catch (e) {
      // 持久化失败不影响本次运行态换肤
    }
    for (const cb of AppTheme.listeners) {
      cb(m);
    }
  }

  /** 取色（key 与 §5.2 表格同名；未知 key 返回红色便于开发期发现） */
  static c(token: string): string {
    const map = AppTheme.isDark() ? DARK_TOKENS : LIGHT_TOKENS;
    const v = map[token];
    return v !== undefined ? v : '#FF0000';
  }

  /** 尺寸取值（§5.3；未知 key 返回 0 便于开发期发现） */
  static n(token: string): number {
    const v = SIZE_TOKENS[token];
    return v !== undefined ? v : 0;
  }

  /** 六色标签盘（HostEdit 选色 / HostList 左侧标签条共用） */
  static tagColors(): string[] {
    return TAG_COLORS;
  }

  /** 终端区恒深底（不随业务界面主题反转，两档各自预置） */
  static termBg(): string {
    return AppTheme.c('term-bg');
  }

  /** 注册模式变更回调，返回句柄（1 基）供 unlisten */
  static listen(cb: ModeListener): number {
    AppTheme.listeners.push(cb);
    return AppTheme.listeners.length;
  }

  static unlisten(id: number): void {
    if (id >= 1 && id <= AppTheme.listeners.length) {
      AppTheme.listeners.splice(id - 1, 1);
    }
  }
}
