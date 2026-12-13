/* 启动锁页（docs/mobile-ui-design.md §6.7 / §7 E3）：生物识别优先、PIN 数字键盘后备、
 * 失败 3 次进入冷却。冷启/回前台触发开关在「我的」里配置（本页只做锁逻辑）。
 *
 * 流程：
 * 1) 检测指纹/面容可用性（userAuth.getAvailableStatus）→ 可用则弹系统生物识别
 *    （UserAuthInstance.auth，系统自带认证浮窗）；
 * 2) 生物识别失败累计 3 次 → 转 PIN 数字键盘（6 位，securestore lock.pin 校验）；
 * 3) PIN 连错 3 次 → 冷却 30s（倒计时期间输入禁用），冷却结束重置计数；
 * 4) 未设置 PIN 且生物识别不可用 → 提示先在「我的」设置（phase=unset）。
 */

import { common } from '@kit.AbilityKit';
import { userAuth } from '@kit.UserAuthenticationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import bridgeMod from 'libeasyssh_napi.so';
import { EText } from '../common/EText';
import { AppTheme } from '../common/Theme';
import { getSecure, setSecure, deleteSecure } from '../common/securestore';
import { t, tf } from '../common/i18n';

const TAG: string = 'easyssh-lock';
const MAX_BIO_FAILS: number = 3;
const MAX_PIN_FAILS: number = 3;
const COOL_SECONDS: number = 30;
const PIN_LEN: number = 6;

@Component
export struct Lock {
  onUnlocked: () => void = () => {
  };
  @State phase: string = 'init'; // bio | pin | cooldown | unset
  @State pin: string = '';
  @State bioFails: number = 0;
  @State failLeft: number = MAX_PIN_FAILS;
  @State coolLeft: number = 0;
  @State msg: string = '';
  @StorageProp('appThemeMode') themeMode: number = 0;
  private ctx: common.UIAbilityContext | null = null;
  private coolTimer: number = -1;
  private bioInstance: userAuth.UserAuthInstance | null = null;
  private bioBusy: boolean = false;
  /** 实际可用的生物识别类型（指纹优先，面容兜底） */
  private bioType: userAuth.UserAuthType = userAuth.UserAuthType.FINGERPRINT;

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.UIAbilityContext;
    const hasPin = this.ctx !== null && (getSecure(this.ctx, 'lock.pin.wrap').length > 0 || getSecure(this.ctx, 'lock.pin').length > 0);
    const bioOk = this.checkBioAvailable();
    if (bioOk) {
      this.phase = 'bio';
      this.startBio();
    } else if (hasPin) {
      this.phase = 'pin';
    } else {
      this.phase = 'unset';
      this.msg = t('mobile.lock.unset');
    }
  }

  aboutToDisappear(): void {
    this.stopBio();
    if (this.coolTimer >= 0) {
      clearInterval(this.coolTimer);
      this.coolTimer = -1;
    }
  }

  /** 指纹优先、面容兜底（ATL1 档），并记录实际可用类型供 auth 使用 */
  private checkBioAvailable(): boolean {
    try {
      userAuth.getAvailableStatus(userAuth.UserAuthType.FINGERPRINT, userAuth.AuthTrustLevel.ATL1);
      this.bioType = userAuth.UserAuthType.FINGERPRINT;
      return true;
    } catch (e) {
      try {
        userAuth.getAvailableStatus(userAuth.UserAuthType.FACE, userAuth.AuthTrustLevel.ATL1);
        this.bioType = userAuth.UserAuthType.FACE;
        return true;
      } catch (e2) {
        return false;
      }
    }
  }

  private startBio(): void {
    if (this.ctx === null || this.bioBusy) {
      return;
    }
    const hasPin = this.ctx !== null && (getSecure(this.ctx, 'lock.pin.wrap').length > 0 || getSecure(this.ctx, 'lock.pin').length > 0);
    if (!hasPin) {
      // 无 PIN 后备时不强推生物识别（系统认证浮窗可能不可取消）
      this.phase = 'unset';
      this.msg = t('mobile.lock.unset');
      return;
    }
    this.bioBusy = true;
    try {
      // hm-int 集成修正：SDK 5.1.1(API 19) 签名 getUserAuthInstance(authParam, widgetParam)，
      // 启动认证用 inst.start()（旧 inst.auth() 已不存在）
      const authParam: userAuth.AuthParam = {
        challenge: new Uint8Array(0),
        authType: [this.bioType],
        authTrustLevel: userAuth.AuthTrustLevel.ATL1
      };
      const widgetParam: userAuth.WidgetParam = {
        title: t('mobile.lock.bioUse')
      };
      const inst: userAuth.UserAuthInstance = userAuth.getUserAuthInstance(authParam, widgetParam);
      this.bioInstance = inst;
      inst.on('result', {
        onResult: (result: userAuth.UserAuthResult): void => {
          this.onBioResult(result);
        }
      });
      inst.start();
    } catch (e) {
      this.bioBusy = false;
      hilog.warn(0, TAG, 'bio auth failed: %{public}s', (e as Error).message);
      this.phase = 'pin';
      this.msg = t('mobile.lock.bioUnavailable');
    }
  }

  private onBioResult(result: userAuth.UserAuthResult): void {
    this.bioBusy = false;
    if (result.result === 0) {
      // C-02：生物识别 = 设备授权 → 取设备密钥库保护的 DEK 副本注回进程（与主密码同一 DEK）
      this.restoreDek();
      this.unlockNow();
      return;
    }
    // 失败（含用户取消）即停：更新提示，由「重试」按钮或切 PIN 重新发起，
    // 避免自动重启造成系统认证浮窗反复弹出
    this.bioFails += 1;
    if (this.bioFails >= MAX_BIO_FAILS) {
      this.stopBio();
      this.phase = 'pin';
      this.msg = tf('mobile.lock.bioFail', [String(this.bioFails)]);
    } else {
      this.msg = tf('mobile.lock.bioFail', [String(this.bioFails)]);
    }
  }

  private stopBio(): void {
    if (this.bioInstance !== null) {
      try {
        this.bioInstance.off('result');
      } catch (e) {
      }
      this.bioInstance = null;
    }
  }

  private startCooldown(): void {
    this.phase = 'cooldown';
    this.coolLeft = COOL_SECONDS;
    this.pin = '';
    if (this.coolTimer >= 0) {
      clearInterval(this.coolTimer);
    }
    this.coolTimer = setInterval(() => {
      this.coolLeft -= 1;
      if (this.coolLeft <= 0) {
        if (this.coolTimer >= 0) {
          clearInterval(this.coolTimer);
          this.coolTimer = -1;
        }
        this.failLeft = MAX_PIN_FAILS;
        this.phase = 'pin';
        this.msg = '';
      }
    }, 1000);
  }

  private unlockNow(): void {
    if (this.coolTimer >= 0) {
      clearInterval(this.coolTimer);
      this.coolTimer = -1;
    }
    this.stopBio();
    this.pin = '';
    this.msg = '';
    this.onUnlocked();
  }

  private tapKey(k: string): void {
    if (this.phase !== 'pin') {
      return;
    }
    if (k === '⌫') {
      if (this.pin.length > 0) {
        this.pin = this.pin.substring(0, this.pin.length - 1);
      }
      return;
    }
    if (k === '✓') {
      this.verifyPin();
      return;
    }
    if (this.pin.length < PIN_LEN) {
      this.pin = this.pin + k;
      if (this.pin.length === PIN_LEN) {
        this.verifyPin();
      }
    }
  }

  /** C-02：生物识别路径恢复 DEK（securestore `masterpw.dek` 由 HUKS/Asset 保护） */
  private restoreDek(): void {
    if (this.ctx === null) {
      return;
    }
    const dek = getSecure(this.ctx, 'masterpw.dek');
    if (dek.length === 0) {
      return;
    }
    try {
      bridgeMod.masterpwImport(dek);
    } catch (e) {
      hilog.warn(0, TAG, 'masterpw import failed: %{public}s', (e as Error).message);
    }
  }

  private verifyPin(): void {
    if (this.ctx === null) {
      return;
    }
    // C-02：优先 wrap（PIN 由主密码 DEK 派生）；旧版明文 lock.pin 保留兼容并就地迁移
    const wrap = getSecure(this.ctx, 'lock.pin.wrap');
    const legacy = getSecure(this.ctx, 'lock.pin');
    if (wrap.length === 0 && legacy.length === 0) {
      this.phase = 'unset';
      this.msg = t('mobile.lock.unset');
      return;
    }
    let ok = false;
    if (wrap.length > 0) {
      try {
        ok = bridgeMod.masterpwUnlockWith(wrap, this.pin);
      } catch (e) {
        ok = false;
      }
    } else {
      ok = this.pin === legacy;
      // 旧摘要校验通过 → 若本会话 DEK 可用则透明升级为 wrap（下次冷启即走新路径）
      if (ok) {
        try {
          if (bridgeMod.masterpwIsUnlocked()) {
            const w: string = bridgeMod.masterpwWrapWith(this.pin);
            if (w.length > 0 && setSecure(this.ctx, 'lock.pin.wrap', w)) {
              deleteSecure(this.ctx, 'lock.pin');
            }
          }
        } catch (e) {
          hilog.warn(0, TAG, 'pin migrate to wrap failed: %{public}s', (e as Error).message);
        }
      }
    }
    if (ok) {
      this.unlockNow();
      return;
    }
    this.pin = '';
    this.failLeft -= 1;
    if (this.failLeft <= 0) {
      this.startCooldown();
    } else {
      this.msg = tf('mobile.lock.pinWrong', [String(this.failLeft)]);
    }
  }

  private pinDots(): string {
    const filled = '●'.repeat(this.pin.length);
    const rest = '○'.repeat(Math.max(0, PIN_LEN - this.pin.length));
    return filled + rest;
  }

  @Builder
  pinKey(k: string) {
    Text(k)
      .fontSize(20)
      .fontWeight(FontWeight.Medium)
      .width(72)
      .height(50)
      .textAlign(TextAlign.Center)
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(AppTheme.n('btn-radius'))
      .fontColor(AppTheme.c('text-primary'))
      .margin(4)
      .onClick(() => {
        this.tapKey(k);
      })
  }

  build() {
    Column({ space: 14 }) {
      Blank().height(36)
      Text('🔒')
        .fontSize(44)
      EText({
        content: t('mobile.lock.title'),
        fsize: 18, weight: FontWeight.Medium,
        color: AppTheme.c('text-primary'), falign: TextAlign.Center
      })

      // ---- 生物识别态 ----
      if (this.phase === 'bio') {
        EText({
          content: t('mobile.lock.bioUse'),
          fsize: 13, color: AppTheme.c('text-secondary'), falign: TextAlign.Center
        })
        Button(t('mobile.lock.bioRetry'))
          .fontSize(14)
          .height(AppTheme.n('target-min'))
          .width('60%')
          .backgroundColor(AppTheme.c('bg-elevated'))
          .fontColor(AppTheme.c('accent'))
          .onClick(() => {
            this.startBio();
          })
        Button(t('mobile.lock.usePin'))
          .fontSize(14)
          .height(AppTheme.n('target-min'))
          .width('60%')
          .backgroundColor(AppTheme.c('bg-elevated'))
          .fontColor(AppTheme.c('text-secondary'))
          .onClick(() => {
            this.stopBio();
            this.bioBusy = false;
            this.phase = 'pin';
          })
      }

      // ---- PIN 态 ----
      if (this.phase === 'pin') {
        EText({
          content: t('mobile.lock.pinUse'),
          fsize: 13, color: AppTheme.c('text-secondary'), falign: TextAlign.Center
        })
        Text(this.pinDots())
          .fontSize(20)
          .fontColor(AppTheme.c('accent'))
          .fontFeature('tnum on')
        Row() {
          this.pinKey('1')
          this.pinKey('2')
          this.pinKey('3')
        }
        Row() {
          this.pinKey('4')
          this.pinKey('5')
          this.pinKey('6')
        }
        Row() {
          this.pinKey('7')
          this.pinKey('8')
          this.pinKey('9')
        }
        Row() {
          this.pinKey('⌫')
          this.pinKey('0')
          this.pinKey('✓')
        }
        Button(t('mobile.lock.bioRetry'))
          .fontSize(13)
          .height(36)
          .backgroundColor(Color.Transparent)
          .fontColor(AppTheme.c('text-muted'))
          .onClick(() => {
            if (this.checkBioAvailable()) {
              this.phase = 'bio';
              this.msg = '';
              this.startBio();
            }
          })
      }

      // ---- 冷却态 ----
      if (this.phase === 'cooldown') {
        Text(tf('mobile.lock.coolFail', [String(this.coolLeft)])).fontSize(14).fontColor(AppTheme.c('danger')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center).fontFeature("'tnum' on")
      }

      // ---- 未设置 PIN ----
      if (this.phase === 'unset') {
        EText({
          content: t('mobile.lock.unset'),
          fsize: 13, color: AppTheme.c('warning'), falign: TextAlign.Center, lines: 3
        })
          .padding({ left: 24, right: 24 })
      }

      // ---- 结果提示 ----
      if (this.msg.length > 0) {
        Text(this.msg).fontSize(12).fontColor(AppTheme.c('text-muted')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
          .padding({ left: 24, right: 24 })
      }

      Blank()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.c('bg-primary'))
    .alignItems(HorizontalAlign.Center)
  }
}
