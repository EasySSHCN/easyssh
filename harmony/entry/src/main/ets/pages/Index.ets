/* EasySSH 鸿蒙 · 双态壳（Web 终端 + 网关 WSS 模式）。
 * ① 未配置（gw.configured != true）：ConfigPage 表单（网关地址/凭据/资源 ID/OTP）
 *    → 登录测试 → preferences 持久化 → 切终端态；
 * ② 已配置：ArkWeb 加载 rawfile/terminal/index.html（xterm.js 本地打包），
 *    数据面经 GatewayBridge（@ohos.net.webSocket + Authorization Bearer）桥接：
 *    页面内 WebSocket 无自定义头能力，网关 auth_guard 仅认 Bearer 头（auth.rs 实读），
 *    故 WSS 连接在 ArkTS 原生侧完成，xterm 仅承担终端 UI。 */

import { webview } from '@kit.ArkWeb';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { mediaquery, display } from '@kit.ArkUI';
import { GatewayBridge } from '../gateway/GatewayBridge';
import { ConfigPage } from './ConfigPage';
import { getSecure } from '../common/securestore';
import { t } from '../common/i18n';
import { UiLangProxy } from '../common/ui-lang';

const PREF_NAME = 'gateway_cfg';
const TAG = 'easyssh-index';

@Entry
@Component
struct Index {
  @State configured: boolean = false;
  @State ready: boolean = false;

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
    this.configured = prefs.getSync('gw.configured', false) as boolean;
    this.ready = true;
  }

  /** 系统返回：终端态先回配置页；配置态才允许退出应用 */
  onBackPress(): boolean {
    if (this.configured) {
      this.configured = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      if (!this.ready) {
        Column() {
          Text('EasySSH').fontSize(20).fontColor('#34d399');
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#0a0f14');
      } else if (this.configured) {
        TerminalScreen({ configured: this.configured });
      } else {
        ConfigPage({ configured: this.configured });
      }
    }
    .width('100%').height('100%')
    .backgroundColor('#0a0f14');
  }
}

@Component
struct TerminalScreen {
  @Link configured: boolean;
  @State tokenInvalid: boolean = false;
  @State otpRequired: boolean = false;
  // 横屏断点：orientation landscape → 顶栏压缩（高度 46→36、按钮字号 12→11），Web 占满剩余高度
  @State isLandscape: boolean = false;
  private mqListener: mediaquery.MediaQueryListener | null = null;
  controller: webview.WebviewController = new webview.WebviewController();
  private bridge: GatewayBridge = new GatewayBridge(this.controller);
  // T1 Web 层 i18n：javaScriptProxy 同步语言桥（GatewayBridge 数据面不动，独立只读对象）
  private uiLang: UiLangProxy = new UiLangProxy();

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    this.bridge.setContext(ctx);
    try {
      this.mqListener = mediaquery.matchMediaSync('(orientation: landscape)');
      this.mqListener.on('change', (res: mediaquery.MediaQueryResult) => {
        this.isLandscape = res.matches;
        this.logBreakpoint('change');
      });
      this.isLandscape = this.mqListener.matches;
      this.logBreakpoint('init');
    } catch (e) {
      hilog.warn(0, TAG, 'mediaquery init failed: %{public}s', (e as Error).message);
    }
    const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
    const base = prefs.getSync('gw.base', 'https://easyssh.cn') as string;
    const authType = prefs.getSync('gw.auth', 'token') as string;
    // 凭据加密迁移：gw.token/gw.password 改由 Asset 加密存储读取（securestore，
    // Asset 失败自动回退 secure_fallback），preferences 中已无明文字段
    const token = getSecure(ctx, 'gw.token');
    const username = prefs.getSync('gw.username', '') as string;
    const password = getSecure(ctx, 'gw.password');
    const resourceId = prefs.getSync('gw.resourceId', '') as string;
    const otp = prefs.getSync('gw.otp', '') as string;
    const ok = this.bridge.configure(base, authType, token, username, password, resourceId, otp);
    if (!ok) {
      this.configured = false;
    }
    this.bridge.onEvent = (kind: string, msg: string) => {
      if (kind === 'token-invalid') {
        this.tokenInvalid = true;
      } else if (kind === 'otp-required') {
        this.otpRequired = true;
      }
    };
  }

  /** 回配置页（重签发 / 补 OTP）；断开数据面避免后台重连 */
  private backToConfig(): void {
    this.bridge.disconnect();
    this.configured = false;
  }

  aboutToDisappear(): void {
    if (this.mqListener !== null) {
      this.mqListener.off('change');
      this.mqListener = null;
    }
  }

  /** hilog 断点证据：orientation + 显示器宽高 + 密度（旋转/resize 时输出） */
  private logBreakpoint(when: string): void {
    try {
      const d = display.getDefaultDisplaySync();
      hilog.info(0, TAG,
        'bp[%{public}s] landscape=%{public}s display=%{public}dx%{public}d density=%{public}f',
        when, String(this.isLandscape), d.width, d.height, d.densityPixels);
    } catch (e) {
      hilog.warn(0, TAG, 'bp log failed: %{public}s', (e as Error).message);
    }
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Text(t('index.title'))
          .fontSize(this.isLandscape ? 13 : 15).fontWeight(FontWeight.Medium).fontColor('#e6eef5');
        Blank();
        Button(t('common.reconnect'))
          .fontSize(this.isLandscape ? 11 : 12)
          .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
          .fontColor('#34d399')
          .onClick(() => { this.bridge.connect(); });
        Button(t('common.disconnect'))
          .fontSize(this.isLandscape ? 11 : 12)
          .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
          .fontColor('#f87171')
          .onClick(() => { this.bridge.disconnect(); });
        Button(t('common.configBtn'))
          .fontSize(this.isLandscape ? 11 : 12)
          .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
          .fontColor('#8aa0b4')
          .onClick(() => { this.bridge.disconnect(); this.configured = false; });
      }
      .width('100%')
      .height(this.isLandscape ? 36 : 46)
      .padding({ left: 12, right: 12 })
      .backgroundColor('#0d151d');

      // 2.1：token 失效红条（含 gw-admin 重新签发引导入口）
      if (this.tokenInvalid || this.otpRequired) {
        Row({ space: 8 }) {
          Text(this.tokenInvalid
            ? t('gw.tokenInvalidHint')
            : t('index.otpBanner'))
            .fontSize(12).fontColor('#f87171')
            .layoutWeight(1)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          Button(t('common.reissueBtn'))
            .fontSize(12).height(28)
            .backgroundColor('#2a1414').borderColor('#f87171').borderWidth(1)
            .fontColor('#f87171')
            .onClick(() => { this.backToConfig(); });
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor('#1a1013')
      }

      Web({ src: $rawfile('terminal/index.html'), controller: this.controller })
        .javaScriptProxy({
          object: this.bridge,
          name: 'easyssh',
          methodList: ['connect', 'disconnect', 'sendB64', 'ping'],
          controller: this.controller
        })
        .javaScriptProxy({
          object: this.uiLang,
          name: 'uilang',
          methodList: ['getLang'],
          controller: this.controller
        })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(true)
        .backgroundColor(Color.Black)
        .layoutWeight(1);
    }
    .width('100%').height('100%')
    .backgroundColor('#0a0f14');
  }
}
