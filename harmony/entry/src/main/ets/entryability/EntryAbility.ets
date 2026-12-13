import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { notificationManager } from '@kit.NotificationKit';
import { window } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { migrateFromPrefs, auditPrefsKeys, getSecure } from '../common/securestore';
import { AppTheme } from '../common/Theme';

const DOMAIN: number = 0x0000;
const TAG: string = 'easyssh';
const PREF_NAME: string = 'gateway_cfg';

export default class EntryAbility extends UIAbility {
  // H2 POC：hdc shell aa start --ps poc 1 时直接路由到 PocPage，不进业务首页
  private openPoc: boolean = false;
  // H2 终端：hdc shell aa start --ps term 1 时路由到 TerminalPage（russh 直连验收）
  private openTerm: boolean = false;
  // 启动锁：回前台重锁只在「经历过后台」后触发（冷启由 Index 直接门控）
  private wasBackground: boolean = false;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onCreate');
    // F-29：E5 通知需要用户授权；未授权时 publish 会被拒（1600004 Notification disabled）
    try {
      notificationManager.requestEnableNotification(this.context).catch((e: Error) => {
        hilog.warn(DOMAIN, TAG, 'requestEnableNotification: %{public}s', e.message);
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'requestEnableNotification throw: %{public}s', (e as Error).message);
    }
    // 凭据加密迁移：老版本 gateway_cfg 中的 gw.token/gw.password 明文 → Asset 加密存储
    // （幂等：迁移后 preferences 字段已删除，二次启动零迁移）
    try {
      const moved = migrateFromPrefs(this.context, 'gateway_cfg', ['gw.token', 'gw.password']);
      if (moved > 0) {
        hilog.info(DOMAIN, TAG, 'credential migration done: %{public}d field(s) → asset', moved);
      }
      auditPrefsKeys(this.context, 'gateway_cfg', ['gw.token', 'gw.password']);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'credential migration failed: %{public}s', (e as Error).message);
    }
    const pocParam = want?.parameters?.['poc'];
    if (pocParam === '1' || pocParam === 1) {
      this.openPoc = true;
      const host = want?.parameters?.['pocHost'];
      const port = want?.parameters?.['pocPort'];
      if (host !== undefined) {
        AppStorage.setOrCreate('pocHost', String(host));
      }
      if (port !== undefined) {
        AppStorage.setOrCreate('pocPort', String(port));
      }
      hilog.info(DOMAIN, TAG, '%{public}s host=%{public}s port=%{public}s',
        'POC route requested', host === undefined ? '-' : String(host), port === undefined ? '-' : String(port));
    }
    const termParam = want?.parameters?.['term'];
    if (termParam === '1' || termParam === 1) {
      this.openTerm = true;
      const termKeys: string[] = ['termHost', 'termPort', 'termUser', 'termPass', 'termAuto', 'termCmd64',
        'termMode', 'termToken', 'termAuth', 'termKey64', 'termKeyPass', 'termFp',
        'termSftpAuto', 'termSftpUploadAuto'];
      for (const k of termKeys) {
        const v = want?.parameters?.[k];
        if (v !== undefined) {
          AppStorage.setOrCreate(k, String(v));
        }
      }
      hilog.info(DOMAIN, TAG, '%{public}s host=%{public}s port=%{public}s auto=%{public}s cmd=%{public}s',
        'Term route requested',
        want?.parameters?.['termHost'] === undefined ? '-' : String(want?.parameters?.['termHost']),
        want?.parameters?.['termPort'] === undefined ? '-' : String(want?.parameters?.['termPort']),
        want?.parameters?.['termAuto'] === undefined ? '-' : String(want?.parameters?.['termAuto']),
        want?.parameters?.['termCmd64'] === undefined ? '-' : 'present');
    }
    // 移动壳：主题令牌初始化（读 ui.themeMode → AppStorage appThemeMode 广播）
    // + 启动锁/会话版本通道默认值（HostList 'hosts.rev'、Index 'lock.relock'）
    AppTheme.init(this.context);
    AppStorage.setOrCreate('lock.relock', '0');
    AppStorage.setOrCreate('hosts.rev', 0);
    // hm-int 集成：UI 语言冷启恢复（Me 页 setLang 持久化 gateway_cfg 'ui.lang'；
    // i18n.detectLang 首次求值时经 AppStorage('ui.lang') 优先于系统语言）
    try {
      const p = preferences.getPreferencesSync(this.context, { name: PREF_NAME });
      const uiLang = `${p.getSync('ui.lang', '')}`;
      if (uiLang.length > 0) {
        AppStorage.setOrCreate('ui.lang', uiLang);
        hilog.info(DOMAIN, TAG, 'ui.lang restored: %{public}s', uiLang);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'ui.lang restore failed: %{public}s', (e as Error).message);
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // F-29：通知授权必须等窗口/上下文就绪后再请求（在 onCreate 里调会报 IPC 通信失败）
    setTimeout(() => {
      try {
        notificationManager.requestEnableNotification(this.context).catch((e: Error) => {
          hilog.warn(DOMAIN, TAG, 'requestEnableNotification: %{public}s', e.message);
        });
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'requestEnableNotification throw: %{public}s', (e as Error).message);
      }
    }, 1500);
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onWindowStageCreate');
    // 路由：POC 页 / 终端直入（--ps term 透传兼容）保持不变；
    // 默认页 pages/Index 内部完成 冷启门控 Lock → TabNav（§6.7 启动锁）
    const targetPage = this.openPoc ? 'pages/PocPage'
      : (this.openTerm ? 'pages/TerminalPage' : 'pages/Index');
    windowStage.loadContent(targetPage, (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'Failed to load the content. Cause: %{public}s', JSON.stringify(err) ?? '');
        return;
      }
      hilog.info(DOMAIN, TAG, '%{public}s', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onForeground');
    // 启动锁回前台触发（§6.7）：后台归来且已启用锁 → Index 弹 Lock 层
    if (this.wasBackground) {
      this.wasBackground = false;
      try {
        const p = preferences.getPreferencesSync(this.context, { name: PREF_NAME });
        const enabled = p.getSync('lock.enabled', false) as boolean;
        if (enabled && getSecure(this.context, 'lock.pin').length > 0) {
          AppStorage.setOrCreate('lock.relock', '1');
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'relock check failed: %{public}s', (e as Error).message);
      }
    }
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onBackground');
    this.wasBackground = true;
  }
}