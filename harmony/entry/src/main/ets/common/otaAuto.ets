/* EasySSH 移动端 OTA 共享逻辑（Me.ets 手动检查 / Index.ets 启动自动检查共用）
 *
 * 统一 mobile 清单（easymobile-ota-v1）契约与 M0 报告 §5 一致：
 * - 清单源固定官方 OTA_MANIFEST_DEFAULT；新版本跳官网下载页由系统确认侧载；
 * - installId / channel / autoPolicy / lastCheckAt 均存于 mePrefs（name = 'mobile_me'）；
 * - lastCheckAt 仅在成功检查（RPC 返回并解析成功）后写入 epoch millis；失败不写；
 * - 自动检查频率：startup（每次启动）/ daily（≥24h）/ weekly（≥7d）/ off；默认 daily；
 *   从未检查（<=0）视为到期；时钟回拨（now < last）保守允许检查。
 * - 网络错误判定：仅 `OTA_NET|` 前缀可重试（最多 3 次，1s/2s 退避）；
 *   `OTA_SIG|` / `OTA_FORMAT|` / `OTA_VERSION|` / `OTA_ARG|` 等永久错误不重试。
 */
import { preferences } from '@kit.ArkData';
import { bundleManager } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';

export const OTA_PREF_NAME: string = 'mobile_me';
export const OTA_MANIFEST_DEFAULT: string = 'https://easyssh.cn/ota/mobile/manifest.json';
export const OTA_DOWNLOAD_PAGE: string = 'https://easyssh.cn/download.html';
export const OTA_INSTALL_ID_KEY: string = 'me.ota.installId';
export const OTA_CHANNEL_KEY: string = 'me.ota.channel';
export const OTA_AUTO_POLICY_KEY: string = 'me.ota.autoPolicy';
export const OTA_LAST_CHECK_AT_KEY: string = 'me.ota.lastCheckAt';
export const OTA_AUTO_DEFAULT_POLICY: string = 'daily';
export const OTA_AUTO_POLICIES: string[] = ['startup', 'daily', 'weekly', 'off'];
/** 启动后延迟自动检查（毫秒） */
export const OTA_AUTO_DELAY_MS: number = 10000;
/** 24 小时 / 7 天（毫秒） */
export const OTA_DAY_MS: number = 24 * 60 * 60 * 1000;
export const OTA_WEEK_MS: number = 7 * OTA_DAY_MS;

export interface OtaVersionInfo {
  version: string;
  code: number;
}

export function otaIsAutoPolicy(policy: string): boolean {
  return policy === 'startup' || policy === 'daily' || policy === 'weekly' || policy === 'off';
}

/** 首次生成并持久化灰度安装标识（仅本地使用，不上报/不打印；失败返回空串） */
export function otaGetInstallId(prefs: preferences.Preferences): string {
  try {
    let id = `${prefs.getSync(OTA_INSTALL_ID_KEY, '')}`.trim();
    if (id.length === 0) {
      id = util.generateRandomUUID(true);
      prefs.putSync(OTA_INSTALL_ID_KEY, id);
      prefs.flush();
    }
    return id;
  } catch (e) {
    return '';
  }
}

/** 设备 API 级别：系统 deviceInfo.sdkApiVersion（非硬编码）；异常/非正返回 0（保守：无匹配变体） */
export function otaGetApiVersion(): number {
  try {
    const api = Number(deviceInfo.sdkApiVersion);
    if (Number.isFinite(api) && api > 0) {
      return api;
    }
  } catch (e) {
  }
  return 0;
}

/** 当前安装包 versionName / versionCode（bundleManager 实读；失败返回空串/0） */
export function otaGetCurrentVersion(): OtaVersionInfo {
  try {
    const info = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    return { version: `${info.versionName}`, code: Number(info.versionCode) };
  } catch (e) {
    return { version: '', code: 0 };
  }
}

export function otaGetChannel(prefs: preferences.Preferences): string {
  try {
    const ch = `${prefs.getSync(OTA_CHANNEL_KEY, 'stable')}`;
    return ch === 'beta' ? 'beta' : 'stable';
  } catch (e) {
    return 'stable';
  }
}

export function otaSetChannel(prefs: preferences.Preferences, channel: string): void {
  const ch = channel === 'beta' ? 'beta' : 'stable';
  try {
    prefs.putSync(OTA_CHANNEL_KEY, ch);
    prefs.flush();
  } catch (e) {
  }
}

export function otaGetAutoPolicy(prefs: preferences.Preferences): string {
  try {
    const raw = `${prefs.getSync(OTA_AUTO_POLICY_KEY, OTA_AUTO_DEFAULT_POLICY)}`;
    return otaIsAutoPolicy(raw) ? raw : OTA_AUTO_DEFAULT_POLICY;
  } catch (e) {
    return OTA_AUTO_DEFAULT_POLICY;
  }
}

export function otaSetAutoPolicy(prefs: preferences.Preferences, policy: string): void {
  if (!otaIsAutoPolicy(policy)) {
    return;
  }
  try {
    prefs.putSync(OTA_AUTO_POLICY_KEY, policy);
    prefs.flush();
  } catch (e) {
  }
}

/** 上次成功检查时刻（epoch millis；未检查/非法返回 0） */
export function otaGetLastCheckAt(prefs: preferences.Preferences): number {
  try {
    const n = Number(prefs.getSync(OTA_LAST_CHECK_AT_KEY, 0));
    return Number.isFinite(n) && n > 0 ? n : 0;
  } catch (e) {
    return 0;
  }
}

/** 仅成功检查后调用；失败路径不得调用 */
export function otaSetLastCheckAt(prefs: preferences.Preferences, ms: number): void {
  try {
    prefs.putSync(OTA_LAST_CHECK_AT_KEY, Math.floor(ms));
    prefs.flush();
  } catch (e) {
  }
}

/** 自动检查是否到期：off 跳过；startup 每次启动；daily ≥24h；weekly ≥7d；
 *  从未检查（last<=0）或时钟回拨（now < last）保守视为到期。 */
export function otaIsAutoDue(policy: string, lastCheckAt: number, nowMs: number): boolean {
  if (policy === 'off') {
    return false;
  }
  if (policy === 'startup') {
    return true;
  }
  if (!(lastCheckAt > 0)) {
    return true;
  }
  if (nowMs < lastCheckAt) {
    return true;
  }
  const elapsed = nowMs - lastCheckAt;
  if (policy === 'weekly') {
    return elapsed >= OTA_WEEK_MS;
  }
  if (policy === 'daily') {
    return elapsed >= OTA_DAY_MS;
  }
  return true;
}

/** 仅网络类错误允许退避重试；SIG/FORMAT/VERSION/ARG 等永久错误一律不重试 */
export function otaIsRetryableError(message: string): boolean {
  return message.startsWith('OTA_NET|');
}

/** notes 截断（弹窗消息长度合理，避免超长文本） */
export function otaTruncateNotes(notes: string, maxLen: number): string {
  const s = notes ? notes : '';
  if (s.length <= maxLen) {
    return s;
  }
  return `${s.substring(0, maxLen)}…`;
}

/** 可取消的等待（用于 1s/2s 重试退避） */
export function otaSleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: (v: void) => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}
