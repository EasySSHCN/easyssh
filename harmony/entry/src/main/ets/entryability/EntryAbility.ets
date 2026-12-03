import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { migrateFromPrefs, auditPrefsKeys } from '../common/securestore';

const DOMAIN: number = 0x0000;
const TAG: string = 'easyssh';

export default class EntryAbility extends UIAbility {
  // H2 POC：hdc shell aa start --ps poc 1 时直接路由到 PocPage，不进业务首页
  private openPoc: boolean = false;
  // H2 终端：hdc shell aa start --ps term 1 时路由到 TerminalPage（russh 直连验收）
  private openTerm: boolean = false;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onCreate');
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
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onWindowStageCreate');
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
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EasySSH EntryAbility onBackground');
  }
}