/* EasySSH 手机版 · 我的（设置）页（我的 Tab，§6.6 / E3 / E4 / E7）。
 *
 * 形态：分组列表（安全 / 连接 / 外观与语言 / 升级反馈 / 关于）+ 页内子面板
 * （panel 状态机，子面板全部内联本文件，规则同 Tools.ets）：
 * - 安全：启动锁开关（生物识别优先+PIN 后备，E3；执行层在 Lock 页/Ability）、
 *         密钥管理（导入粘贴→securestore 加密；生成/诊断 TODO）、known_hosts 指纹列表（真实数据，
 *         TerminalPage 落盘 preferences kh.<host:port> / kh.gw.<resourceId>）
 * - 连接：网关配置（复用 ConfigPage/GatewayApi 表单语义与同一组存储键 gw.*，
 *         token/password 走 securestore；两页共享同一份数据）、SPA 默认参数（me.spa，
 *         新敲门卡的默认值源）、备份与同步（WebDAV 地址/账号/推拉/最近同步，E4）
 * - 外观与语言：主题暗/浅（调 AppTheme，签名假设见 TODO）、终端皮肤五选（同 Windows）、
 *         字号步进；四语单选（zh-CN/zh-TW/en/ko，立即生效待 i18n setLang 集成）
 * - 升级/反馈/关于：版本（bridgeMod.version() 实读）、检查更新（OTA 自建通道：清单
 *   Ed25519 验签 + HAP 下载 SHA256 校验 + hdc 安装指引，YG 2026-12-10 拍板）、反馈（TODO）
 *
 * 数据面：preferences 文件 mobile_me（键 me.*）+ securestore（meKey.<id> / me.dav.pass）
 * + 网关数据复用 gateway_cfg 文件（gw.* 键，与 ConfigPage 完全同源）。
 */

import bridgeMod from 'libeasyssh_napi.so';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common, bundleManager } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { t, tf, setLang } from '../common/i18n';
import { setSecure, getSecure, deleteSecure } from '../common/securestore';
import { GatewayApi } from '../gateway/GatewayApi';
import { AppTheme, ThemeMode } from '../common/Theme';
import { EText } from '../common/EText';

const TAG: string = 'easyssh-me';
const PREF_ME: string = 'mobile_me';
const PREF_GW: string = 'gateway_cfg'; // 与 ConfigPage/TerminalPage/GatewayBridge 同一文件
const TERM_SKINS: string[] = ['dracula', 'pure', 'solar', 'light', 'matrix'];
const LANG_CODES: string[] = ['zh-CN', 'zh-TW', 'en', 'ko'];
/** OTA 清单默认地址（自建 OTA 通道，与安卓 /ota/android/ 分开；由 scripts/harmony-ota-publish.ps1 发布） */
const OTA_MANIFEST_DEFAULT: string = 'https://easyssh.cn/ota/harmony/manifest.json';

/* ---------- 本页词条（集成收口：词典已并入 common/i18n.ets mobile 段，走全局 t() 回落链） ---------- */

function mt(key: string): string {
  return t(key);
}

/* ---------- 数据模型 ---------- */

interface KhEntry {
  key: string;   // preferences 键：kh.<host:port> / kh.gw.<resourceId>
  fp: string;    // "SHA256:xxxx"
}

interface MeKey {
  id: string;
  name: string;
  algo: string;  // 简单前缀识别（OpenSSH/PPK）；精确指纹待 NAPI
  pubLine?: string; // it-s2 keyGenerate 产出：authorized_keys 行（列表副文本展示）
}

/* ---------- it-s2 WebDAV 同步 payload（.esshbak 解包后的 JSON 结构） ---------- */

class SyncData {
  config: Record<string, Object> = {};
  knownHosts: Record<string, string> = {};
}

class SyncPayload {
  version: number = 1;
  createdAt: number = 0;
  app: string = 'easyssh';
  /** C-03：产出设备名（跨端冲突提示用；桌面/安卓包可能为空 → 显示「未知设备」） */
  device: string = '';
  data: SyncData = new SyncData();
}

/** C-03：一条会话冲突（同一 host:port:user 两端都有、且本地 mtime 更新） */
interface SyncConflict {
  key: string;
  name: string;
  localId: string;
  localAt: number;
  remoteAt: number;
  remoteDevice: string;
  remoteRaw: string;
}

/** 同步打包覆盖的数据键（扁平键值；pull 时对称写回） */
const SYNC_TOOL_KEYS: string[] = ['tools.forwards', 'tools.knock', 'tools.macros',
  'tools.quick', 'tools.bcCandidates', 'tools.bcSelected', 'tools.ping'];

interface SpaDefaults {
  host: string;
  ports: string;
  delayMs: number;
  encrypt: boolean;
}

/** otaCheck() 返回 JSON 的结构（与 crates/easyssh-ohos/src/ota.rs 逐键对应） */
interface OtaInfo {
  updateAvailable: boolean;
  currentVersion: string;
  currentVersionCode: number;
  version: string;
  versionCode: number;
  url: string;
  sha256: string;
  notes: string;
  releaseDate: string;
  size: number;
  filename: string;
  pubkeyFingerprint: string;
}

function fmtTime2(ms: number): string {
  if (ms <= 0) {
    return '—';
  }
  const d = new Date(ms);
  const p2 = (v: number): string => {
    return v < 10 ? `0${v}` : `${v}`;
  };
  return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())} ${p2(d.getHours())}:${p2(d.getMinutes())}`;
}

@Component
export struct MePage {
  @State panel: string = '';  // ''=分组列表 | security|gateway|spa|sync|appearance|lang|about
  @State toast: string = '';
  // 安全
  @State appLockOn: boolean = false;
  @State keys: MeKey[] = [];
  @State khList: KhEntry[] = [];
  @State keyDialogOpen: boolean = false;
  @State keyName: string = '';
  @State keyText: string = '';
  // 网关
  @State gwAuth: string = 'token';
  @State gwBase: string = '';
  @State gwToken: string = '';
  @State gwUser: string = '';
  @State gwPass: string = '';
  @State gwResource: string = '';
  @State gwOtp: string = '';
  @State gwTesting: boolean = false;
  // 同步
  @State davUrl: string = '';
  @State davUser: string = '';
  @State davPass: string = '';
  @State davPassphrase: string = ''; // it-s2：备份包信封口令（会话内输入，不持久化）
  @State syncLastAt: number = 0;
  @State syncBusy: string = '';
  // 启动锁（E3）：lock.enabled 持久化于 gateway_cfg（与 Index/EntryAbility 消费键一致）；
  // PIN 存 securestore 'lock.pin'（Lock.ets 校验同一键）。rev-review：旧 me.appLock 键废弃。
  @State pinDialogOpen: boolean = false;
  @State pin1: string = '';
  @State pin2: string = '';
  @State pinMsg: string = '';
  // C-02 主密码（与桌面 Argon2id wrap:v3 同源）：wrap 存 preferences me.masterpw.wrap；
  // PIN 由同一 DEK 包一层（securestore lock.pin.wrap）→ 两把锁派生同一根密钥。
  @State mpwSet: boolean = false;
  @State mpwUnlocked: boolean = false;
  @State mpwDialogOpen: boolean = false;
  @State mpwMode: string = 'set'; // 'set' | 'change'
  @State mpwOld: string = '';
  @State mpwNew: string = '';
  @State mpwNew2: string = '';
  @State mpwMsg: string = '';
  // C-03：同步冲突（同一会话两端都改过且本地更新）→ 列表弹层逐项裁决
  @State syncConflicts: SyncConflict[] = [];
  @State conflictOpen: boolean = false;
  /** C-03 合并回执计数（新增/更新；冲突见 syncConflicts.length） */
  pullAdded: number = 0;
  pullUpdated: number = 0;
  // SPA 默认参数
  @State spaHost: string = '';
  @State spaPorts: string = '';
  @State spaDelay: string = '100';
  @State spaEncrypt: boolean = false;
  @State spaKey: string = '';        // it-s2：SPA Key（securestore me.spa.key）
  // 密钥生成（it-s2 keyGenerate）
  @State keyGenBusy: boolean = false;
  // 外观与语言（themeMode 仅作本页 UI 选择态；真实持久化由 AppTheme 管理：gateway_cfg ui.themeMode）
  @State themeMode: string = 'dark';
  @State termSkin: string = 'dracula';
  @State fontSize: number = 14;
  @State langCode: string = 'zh-CN';
  // 关于
  @State versionText: string = '';
  @State checking: boolean = false;
  // OTA（自建 OTA 兼容：清单验签 → 下载 → hdc 安装指引）
  @State otaUrl: string = OTA_MANIFEST_DEFAULT;
  @State otaPubkey: string = '';
  @State otaDialogOpen: boolean = false;
  @State otaVersion: string = '';
  @State otaNotes: string = '';
  @State otaReleaseDate: string = '';
  @State otaSize: number = 0;
  @State otaDlUrl: string = '';
  @State otaDlSha: string = '';
  @State otaDlName: string = '';
  @State otaBusy: boolean = false;
  @State otaPct: number = 0;
  @State otaPath: string = '';
  @State otaGuideOpen: boolean = false;
  @State otaCmd: string = '';

  aboutToAppear(): void {
    this.loadAll();
    try {
      this.versionText = `${bridgeMod.version()}`;
    } catch (e) {
      this.versionText = '';
      hilog.warn(0, TAG, 'version() fail: %{public}s', (e as Error).message);
    }
  }

  /* ---------- preferences / securestore ---------- */

  private mePrefs(): preferences.Preferences {
    const ctx = getContext(this) as common.UIAbilityContext;
    return preferences.getPreferencesSync(ctx, { name: PREF_ME });
  }

  private loadAll(): void {
    try {
      const p = this.mePrefs();
      // rev-review 修复（E3 键位脱节）：读 gateway_cfg lock.enabled（Index/EntryAbility/Lock
      // 消费的就是这个键；旧 me.appLock 键从未被锁层读取，开关此前不生效）
      const ctx = getContext(this) as common.UIAbilityContext;
      const gw = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      this.appLockOn = gw.getSync('lock.enabled', false) as boolean;
      // C-02：主密码状态（wrap 存在=已设；进程内是否已解锁由 Rust 缓存判定）
      this.mpwSet = `${p.getSync('me.masterpw.wrap', '')}`.length > 0;
      try {
        this.mpwUnlocked = bridgeMod.masterpwIsUnlocked();
      } catch (e) {
        this.mpwUnlocked = false;
      }
      this.spaHost = `${p.getSync('me.spa.host', '')}`;
      this.spaPorts = `${p.getSync('me.spa.ports', '')}`;
      this.spaDelay = `${p.getSync('me.spa.delay', 100)}`;
      this.spaEncrypt = p.getSync('me.spa.encrypt', false) as boolean;
      this.spaKey = getSecure(getContext(this) as common.UIAbilityContext, 'me.spa.key');
      this.davUrl = `${p.getSync('me.dav.url', '')}`;
      this.davUser = `${p.getSync('me.dav.user', '')}`;
      this.syncLastAt = Number(p.getSync('me.sync.lastAt', 0));
      this.themeMode = AppTheme.isDark() ? 'dark' : 'light';
      this.termSkin = `${p.getSync('me.termSkin', 'dracula')}`;
      this.fontSize = Number(p.getSync('me.fontSize', 14));
      this.langCode = `${p.getSync('me.lang', 'zh-CN')}`;
      this.otaUrl = `${p.getSync('me.ota.url', OTA_MANIFEST_DEFAULT)}`;
      this.otaPubkey = `${p.getSync('me.ota.pubkey', '')}`;
      const keysRaw = `${p.getSync('me.keys', '[]')}`;
      try {
        const arr = JSON.parse(keysRaw) as MeKey[];
        this.keys = Array.isArray(arr) ? arr : [];
      } catch (e) {
        this.keys = [];
      }
    } catch (e) {
      hilog.warn(0, TAG, 'loadAll fail: %{public}s', (e as Error).message);
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    this.davPass = getSecure(ctx, 'me.dav.pass');
    this.loadKh();
  }

  private loadGwForm(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      this.gwBase = `${p.getSync('gw.base', '')}`;
      this.gwAuth = `${p.getSync('gw.auth', 'token')}`;
      this.gwUser = `${p.getSync('gw.username', '')}`;
      this.gwResource = `${p.getSync('gw.resourceId', '')}`;
      this.gwOtp = `${p.getSync('gw.otp', '')}`;
    } catch (e) {
      hilog.warn(0, TAG, 'loadGwForm fail: %{public}s', (e as Error).message);
    }
    const ctx2 = getContext(this) as common.UIAbilityContext;
    this.gwToken = getSecure(ctx2, 'gw.token');
    this.gwPass = getSecure(ctx2, 'gw.password');
  }

  /** known_hosts 指纹列表（真实数据：TerminalPage 首连落盘 kh.*） */
  private loadKh(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      const all = p.getAllSync() as Record<string, Object>;
      const list: KhEntry[] = [];
      const ks = Object.keys(all);
      for (let i = 0; i < ks.length; i++) {
        if (ks[i].startsWith('kh.')) {
          const e: KhEntry = { key: ks[i], fp: `${all[ks[i]]}` };
          list.push(e);
        }
      }
      this.khList = list;
    } catch (e) {
      this.khList = [];
    }
  }

  private deleteKh(key: string): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      p.deleteSync(key);
      p.flush();
      this.loadKh();
      this.showToast(mt('mobile.me.deleted2'));
    } catch (e) {
      this.showToast(`${mt('mobile.me.invalid')}: ${(e as Error).message}`);
    }
  }

  private showToast(msg: string): void {
    this.toast = msg;
    setTimeout(() => {
      if (this.toast === msg) {
        this.toast = '';
      }
    }, 2200);
  }

  private parseIntOr2(s: string, def: number): number {
    const v = Number.parseInt(s.trim());
    return Number.isNaN(v) ? def : v;
  }

  /* ---------- 动作 ---------- */

  private saveGw(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      p.putSync('gw.base', this.gwBase.trim());
      p.putSync('gw.auth', this.gwAuth);
      p.putSync('gw.username', this.gwUser.trim());
      p.putSync('gw.resourceId', this.gwResource.trim());
      p.putSync('gw.otp', this.gwOtp.trim());
      p.putSync('gw.configured', true);
      p.flush();
      // 敏感字段走 securestore（与 ConfigPage 同键：空值=删除）
      setSecure(ctx, 'gw.token', this.gwToken.trim());
      setSecure(ctx, 'gw.password', this.gwPass);
    } catch (e) {
      this.showToast(`${mt('mobile.me.invalid')}: ${(e as Error).message}`);
      return;
    }
    this.showToast(mt('mobile.me.gwSaved'));
  }

  private async testGw(): Promise<void> {
    if (this.gwTesting) {
      return;
    }
    this.gwTesting = true;
    try {
      const out = await GatewayApi.login(this.gwBase, this.gwAuth, this.gwToken,
        this.gwUser, this.gwPass, this.gwResource, this.gwOtp);
      this.showToast(out.ok ? mt('mobile.me.gwTestOk') : `${mt('mobile.me.gwTestFail')} ${out.message}`);
    } catch (e) {
      this.showToast(`${mt('mobile.me.gwTestFail')} ${(e as Error).message}`);
    }
    this.gwTesting = false;
  }

  /** it-s2：keyGenerate('ed25519') 生成密钥对——privateKeyPem 存 securestore(meKey.<id>)，
   *  pubLine/fingerprint 进列表展示（pubLine 可直接贴服务器 authorized_keys）。 */
  private async generateKey(): Promise<void> {
    if (this.keyGenBusy) {
      return;
    }
    this.keyGenBusy = true;
    try {
      const r: string = await bridgeMod.keyGenerate('ed25519', undefined, undefined);
      const v: Record<string, Object> = JSON.parse(r) as Record<string, Object>;
      const id = `key${Date.now()}`;
      const ctx = getContext(this) as common.UIAbilityContext;
      if (!setSecure(ctx, `meKey.${id}`, `${v['privateKeyPem']}`)) {
        this.showToast(mt('mobile.me.invalid'));
        return;
      }
      const fp = `${v['fingerprint']}`;
      const pubLine = `${v['pubLine']}`;
      const k: MeKey = {
        id: id,
        name: fp,
        algo: `ed25519 · ${pubLine}`,
        pubLine: pubLine
      };
      this.keys = this.keys.concat([k]);
      try {
        const p = this.mePrefs();
        p.putSync('me.keys', JSON.stringify(this.keys));
        p.flush();
      } catch (e) {
      }
      this.showToast(tf('mobile.me.keyGenOk', [fp]));
    } catch (e) {
      this.showToast(`${(e as Error).message}`);
    } finally {
      this.keyGenBusy = false;
    }
  }

  private importKey(): void {
    if (this.keyName.trim().length === 0 || this.keyText.trim().length === 0) {
      this.showToast(mt('mobile.me.invalid'));
      return;
    }
    const id = `key${Date.now()}`;
    const ctx = getContext(this) as common.UIAbilityContext;
    if (!setSecure(ctx, `meKey.${id}`, this.keyText.trim())) {
      this.showToast(mt('mobile.me.invalid'));
      return;
    }
    const txt = this.keyText.trim();
    let algo = 'KEY';
    if (txt.indexOf('PuTTY-User-Key') >= 0) {
      algo = 'PPK';
    } else if (txt.indexOf('OPENSSH PRIVATE KEY') >= 0) {
      algo = 'OpenSSH';
    } else if (txt.indexOf('BEGIN RSA PRIVATE KEY') >= 0) {
      algo = 'PEM-RSA';
    }
    const k: MeKey = { id: id, name: this.keyName.trim(), algo: algo };
    this.keys = this.keys.concat([k]);
    try {
      const p = this.mePrefs();
      p.putSync('me.keys', JSON.stringify(this.keys));
      p.flush();
    } catch (e) {
      hilog.warn(0, TAG, 'save keys fail: %{public}s', (e as Error).message);
    }
    this.keyName = '';
    this.keyText = '';
    this.keyDialogOpen = false;
    this.showToast(mt('mobile.me.keySaved'));
  }

  private deleteKey(idx: number): void {
    const k = this.keys[idx];
    const ctx = getContext(this) as common.UIAbilityContext;
    deleteSecure(ctx, `meKey.${k.id}`);
    this.keys.splice(idx, 1);
    try {
      const p = this.mePrefs();
      p.putSync('me.keys', JSON.stringify(this.keys));
      p.flush();
    } catch (e) {
    }
    this.keys = this.keys.slice();
    this.showToast(mt('mobile.me.deleted2'));
  }

  private saveSpa(): void {
    try {
      const p = this.mePrefs();
      p.putSync('me.spa.host', this.spaHost.trim());
      p.putSync('me.spa.ports', this.spaPorts.trim());
      p.putSync('me.spa.delay', this.parseIntOr2(this.spaDelay, 100));
      p.putSync('me.spa.encrypt', this.spaEncrypt);
      p.flush();
      // it-s2：SPA Key 存 securestore（Tools 敲门 SPA 模式与Knock 面板共用同一键）
      setSecure(getContext(this) as common.UIAbilityContext, 'me.spa.key', this.spaKey.trim());
    } catch (e) {
      this.showToast(mt('mobile.me.invalid'));
      return;
    }
    this.showToast(mt('mobile.me.spaSaved'));
  }

  private saveSync(): void {
    try {
      const p = this.mePrefs();
      p.putSync('me.dav.url', this.davUrl.trim());
      p.putSync('me.dav.user', this.davUser.trim());
      p.flush();
      const ctx = getContext(this) as common.UIAbilityContext;
      setSecure(ctx, 'me.dav.pass', this.davPass);
    } catch (e) {
      this.showToast(mt('mobile.me.invalid'));
      return;
    }
    this.showToast(mt('mobile.me.syncSaved'));
  }

  /** 启动锁开关（rev-review E3 修复）：开=需已有 PIN（无则先弹设置）；关=直接落 lock.enabled */
  private toggleAppLock(on: boolean): void {
    this.appLockOn = on;
    if (!on) {
      this.writeLockEnabled(false);
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    // C-02：PIN 可能以 wrap 形式存在（lock.pin.wrap）或旧明文（lock.pin）
    const hasPin = getSecure(ctx, 'lock.pin.wrap').length > 0 || getSecure(ctx, 'lock.pin').length > 0;
    if (hasPin) {
      this.writeLockEnabled(true);
    } else {
      // 未设 PIN：先弹设置对话框（6 位两遍确认），成功后自动启用
      this.appLockOn = false;
      this.pin1 = '';
      this.pin2 = '';
      this.pinMsg = '';
      this.pinDialogOpen = true;
    }
  }

  private writeLockEnabled(on: boolean): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const gw = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      gw.putSync('lock.enabled', on);
      gw.flush();
    } catch (e) {
      hilog.warn(0, TAG, 'write lock.enabled fail: %{public}s', (e as Error).message);
    }
  }

  /** PIN 设置保存：6 位两遍一致 → **由主密码 DEK 派生** wrap（C-02）→ 启用锁。
   *  - 已设主密码且已解锁：`lock.pin.wrap = masterpwWrapWith(pin)`（PIN 与主密码同一 DEK）；
   *  - 未设主密码 / 未解锁：引导先去设主密码（不再落独立 SHA-256 摘要），
   *    除非旧版本已有 `lock.pin`（此时允许保留旧路径以保证不锁死，并提示升级）。 */
  private pinDialogSave(): void {
    if (this.pin1.length !== 6 || !/^[0-9]{6}$/.test(this.pin1)) {
      this.pinMsg = mt('mobile.me.pinLen');
      return;
    }
    if (this.pin1 !== this.pin2) {
      this.pinMsg = mt('mobile.me.pinMismatch');
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    // C-02：优先走主密码派生（同一 DEK）
    if (bridgeMod.masterpwIsUnlocked()) {
      try {
        const wrap: string = bridgeMod.masterpwWrapWith(this.pin1);
        if (wrap.length > 0 && setSecure(ctx, 'lock.pin.wrap', wrap)) {
          // 迁移完成：旧摘要删除（此后 PIN 只经 wrap 校验）
          deleteSecure(ctx, 'lock.pin');
          this.pinDialogOpen = false;
          this.appLockOn = true;
          this.writeLockEnabled(true);
          this.showToast(mt('mobile.me.pinSaved'));
          return;
        }
      } catch (e) {
        this.pinMsg = (e as Error).message;
        return;
      }
    }
    if (this.mpwSet) {
      // 已设主密码但本会话未解锁：先解锁再设 PIN（避免 PIN 与主密码脱钩）
      this.pinMsg = mt('mobile.me.mpwNeedUnlock');
      return;
    }
    if (getSecure(ctx, 'lock.pin').length > 0) {
      // 老用户兼容：已有旧 PIN 摘要时允许覆盖（稍后设主密码会自动迁移为 wrap）
      if (!setSecure(ctx, 'lock.pin', this.pin1)) {
        this.pinMsg = mt('mobile.me.pinMismatch');
        return;
      }
      this.pinDialogOpen = false;
      this.appLockOn = true;
      this.writeLockEnabled(true);
      this.showToast(mt('mobile.me.pinSaved'));
      return;
    }
    // 全新用户：必须先设主密码（PIN 只能由主密码派生）
    this.pinMsg = mt('mobile.me.mpwFirst');
  }

  /* ---------- C-02 主密码（与桌面同源 Argon2id wrap:v3） ---------- */

  /** 打开主密码对话框（set / change） */
  private openMpwDialog(mode: string): void {
    // F-19 探针：真机点击后看 hilog 是否出现此行（区分 onClick 未触发 / 弹层未渲染）
    hilog.info(0, TAG, 'mpw open mode=%{public}s open=%{public}s', mode, String(this.mpwDialogOpen));
    if (mode === 'change' && !bridgeMod.masterpwIsUnlocked()) {
      this.showToast(mt('mobile.me.mpwNeedUnlock'));
    }
    this.mpwMode = mode;
    this.mpwOld = '';
    this.mpwNew = '';
    this.mpwNew2 = '';
    this.mpwMsg = '';
    this.mpwDialogOpen = true;
  }

  /** 主密码保存：set=首次生成 DEK 并包 wrap；change=旧密码解 → 新密码重包；unlock=解 wrap */
  private mpwSave(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = this.mePrefs();
      if (this.mpwMode === 'unlock') {
        if (this.mpwNew.length === 0) {
          this.mpwMsg = mt('mobile.me.mpwPh');
          return;
        }
        const wrap = `${p.getSync('me.masterpw.wrap', '')}`;
        if (!bridgeMod.masterpwUnlock(wrap, this.mpwNew)) {
          this.mpwMsg = mt('mobile.me.mpwWrong');
          return;
        }
        // 设备密钥保护副本（生物识别/后续会话取用）
        setSecure(ctx, 'masterpw.dek', bridgeMod.masterpwExportDek());
        this.mpwUnlocked = true;
        this.mpwDialogOpen = false;
        this.showToast(mt('mobile.me.mpwUnlockedOk'));
        return;
      }
      if (this.mpwNew.length < 8) {
        this.mpwMsg = mt('mobile.me.mpwLen');
        return;
      }
      if (this.mpwNew !== this.mpwNew2) {
        this.mpwMsg = mt('mobile.me.mpwMismatch');
        return;
      }
      if (this.mpwMode === 'set') {
        const wrap: string = bridgeMod.masterpwInit(this.mpwNew);
        if (wrap.length === 0) {
          this.mpwMsg = mt('mobile.me.mpwFail');
          return;
        }
        p.putSync('me.masterpw.wrap', wrap);
        p.flush();
        // 设备密钥保护下的 DEK 副本（生物识别/后续会话取用；Asset 由 HUKS 保护）
        const dekB64: string = bridgeMod.masterpwExportDek();
        setSecure(ctx, 'masterpw.dek', dekB64);
        this.mpwSet = true;
        this.mpwUnlocked = true;
        this.showToast(mt('mobile.me.mpwSetOk'));
      } else {
        const oldWrap = `${p.getSync('me.masterpw.wrap', '')}`;
        const newWrap: string = bridgeMod.masterpwChange(oldWrap, this.mpwOld, this.mpwNew);
        p.putSync('me.masterpw.wrap', newWrap);
        p.flush();
        const dekB64: string = bridgeMod.masterpwExportDek();
        setSecure(ctx, 'masterpw.dek', dekB64);
        this.mpwUnlocked = true;
        this.showToast(mt('mobile.me.mpwChanged'));
      }
      this.mpwDialogOpen = false;
    } catch (e) {
      this.mpwMsg = (e as Error).message;
    }
  }

  /** 立即锁定：清进程内 DEK（PIN wrap 仍可解锁，主密码可重解） */
  private lockMasterpw(): void {
    bridgeMod.masterpwLock();
    this.mpwUnlocked = false;
    this.showToast(mt('mobile.me.mpwLocked'));
  }

  private webdavTransfer(kind: string): void {
    // it-s2 接线：webdavPush/webdavPull（.esshbak 信封，桌面版同格式互通）。
    // payload 由 ArkTS 组装（会话/工具/快捷命令/外观 + known_hosts，网关 token/password
    // 与 SSH 口令等敏感字段经 securestore 存储本就不在 preferences，天然不入包）；
    // pull 为覆盖写入语义（文案已注明）。
    const url = this.davUrl.trim();
    if (url.length === 0) {
      this.showToast(mt('mobile.me.syncNeedUrl'));
      return;
    }
    const passphrase = this.davPassphrase.trim();
    if (passphrase.length < 8) {
      this.showToast(mt('mobile.me.passphraseBad'));
      return;
    }
    if (this.syncBusy !== '') {
      return;
    }
    this.syncBusy = kind;
    const cfg: Record<string, Object> = {
      'url': url,
      'username': this.davUser.trim(),
      'password': this.davPass,
      'passphrase': passphrase,
      'filename': 'easyssh-backup.esshbak'
    };
    if (kind === 'push') {
      cfg['data'] = JSON.stringify(this.buildSyncPayload());
    }
    this.doWebdavTransfer(kind, JSON.stringify(cfg));
  }

  private async doWebdavTransfer(kind: string, cfgJson: string): Promise<void> {
    try {
      if (kind === 'push') {
        const r: string = await bridgeMod.webdavPush(cfgJson);
        const v: Record<string, Object> = JSON.parse(r) as Record<string, Object>;
        this.markSyncNow();
        this.showToast(tf('mobile.me.syncPushOk', [String(v['bytes'])]));
      } else {
        const payloadStr: string = await bridgeMod.webdavPull(cfgJson);
        this.applySyncPayload(JSON.parse(payloadStr) as SyncPayload);
        this.markSyncNow();
        // C-03：合并语义回执（新增/更新/冲突计数），冲突非空时另有裁决弹层
        this.showToast(tf('mobile.me.syncPullOkMerge',
          [String(this.pullAdded), String(this.pullUpdated), String(this.syncConflicts.length)]));
      }
    } catch (e) {
      const msg: string = `${(e as Error).message}`;
      // 旧名兼容（P1 跨端文件名统一的配套）：早期鸿蒙版本用 easyssh-mobile.esshbak 推送，
      // 统一为 easyssh-backup.esshbak 后这些历史备份会成为孤儿；拉取命中 404 时回退旧名再试一次。
      if (kind === 'pull' && msg.indexOf('404') >= 0) {
        try {
          const legacyCfg: Record<string, Object> = JSON.parse(cfgJson) as Record<string, Object>;
          legacyCfg['filename'] = 'easyssh-mobile.esshbak';
          const legacyPayload: string = await bridgeMod.webdavPull(JSON.stringify(legacyCfg));
          this.applySyncPayload(JSON.parse(legacyPayload) as SyncPayload);
          this.markSyncNow();
          this.showToast(tf('mobile.me.syncPullOkMerge',
            [String(this.pullAdded), String(this.pullUpdated), String(this.syncConflicts.length)]));
        } catch (e2) {
          this.showToast(msg);
        }
      } else {
        this.showToast(msg);
      }
    } finally {
      this.syncBusy = '';
    }
  }

  /** 组装备份 payload：{version,createdAt,app,data:{config,knownHosts}}。
   *  config 扁平键值（preferences 原样 JSON 字符串）；敏感凭据（SSH 口令/私钥口令短语/
   *  网关 token）在 securestore，不入包。
   *  rev-review 修复（跨端互读）：
   *  - knownHosts 键剥掉内部 'kh.' 前缀，与桌面版/安卓版 'host:port' 键同构；
   *    kh.gw.<resourceId> 属本机网关资源命名空间，不入包；
   *  - 额外输出桌面版可消费的 config.sessions 数组（session_key=host:port:user 口径，
   *    不含密码/网关 token，strip_gateway_secrets 同语义脱敏）。 */
  private buildSyncPayload(): SyncPayload {
    const p = new SyncPayload();
    p.createdAt = Math.floor(Date.now() / 1000);
    p.device = this.deviceLabel();
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const gw = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      const tools = preferences.getPreferencesSync(ctx, { name: 'mobile_tools' });
      const config: Record<string, Object> = {
        'hosts.index': `${gw.getSync('hosts.index', '[]')}`,
        'hosts.items': this.collectHosts(gw),
        'term.quickCmds': `${gw.getSync('term.quickCmds', '[]')}`,
        'me.termSkin': `${this.mePrefs().getSync('me.termSkin', 'dracula')}`,
        'me.fontSize': `${this.mePrefs().getSync('me.fontSize', 14)}`,
        'me.spa.host': `${this.mePrefs().getSync('me.spa.host', '')}`,
        'me.spa.ports': `${this.mePrefs().getSync('me.spa.ports', '')}`,
        'me.spa.delay': `${this.mePrefs().getSync('me.spa.delay', 100)}`,
        'me.spa.encrypt': `${this.mePrefs().getSync('me.spa.encrypt', false)}`
      };
      for (const k of SYNC_TOOL_KEYS) {
        config[k] = `${tools.getSync(k, '[]')}`;
      }
      config['sessions'] = this.collectSessionsDesktop(gw);
      p.data.config = config;
      const kh: Record<string, string> = {};
      const all = gw.getAllSync() as Record<string, Object>;
      const ks = Object.keys(all);
      for (const k of ks) {
        if (k.startsWith('kh.') && !k.startsWith('kh.gw.')) {
          kh[k.substring(3)] = `${all[k]}`;
        }
      }
      p.data.knownHosts = kh;
    } catch (e) {
      hilog.warn(0, TAG, 'buildSyncPayload fail: %{public}s', (e as Error).message);
    }
    return p;
  }

  /** host.<id> 记录 → 桌面版 config.sessions 数组（host:port:user 口径；非敏感字段） */
  private collectSessionsDesktop(gw: preferences.Preferences): Array<Record<string, Object>> {
    const out: Array<Record<string, Object>> = [];
    try {
      const ids = JSON.parse(`${gw.getSync('hosts.index', '[]')}`) as string[];
      for (const id of ids) {
        const raw = `${gw.getSync('host.' + id, '')}`;
        if (raw.length === 0) {
          continue;
        }
        const rec = JSON.parse(raw) as Record<string, Object>;
        const host = `${rec['host'] ?? ''}`;
        if (host.length === 0) {
          continue;
        }
        const port = typeof rec['port'] === 'number' ? rec['port'] : 22;
        const user = `${rec['user'] ?? ''}`;
        const item: Record<string, Object> = {
          'name': `${rec['name'] ?? host}`,
          'host': host,
          'port': port,
          'username': user
        };
        const note = `${rec['note'] ?? ''}`;
        if (note.length > 0) {
          item['note'] = note;
        }
        const group = `${rec['group'] ?? ''}`;
        if (group.length > 0) {
          item['group'] = group;
        }
        const colorIdx = typeof rec['colorIdx'] === 'number' ? rec['colorIdx'] : -1;
        if (colorIdx >= 0 && colorIdx < AppTheme.tagColors().length) {
          item['color'] = AppTheme.tagColors()[colorIdx];
        }
        out.push(item);
      }
    } catch (e) {
      hilog.warn(0, TAG, 'collectSessionsDesktop fail: %{public}s', (e as Error).message);
    }
    return out;
  }

  /** 桌面/安卓来源 sessions 数组并入本地会话（host:port:user 去重；敏感字段一律不落数据层） */
  private importDesktopSessions(gw: preferences.Preferences,
    cfg: Record<string, Object>): void {
    try {
      const raw = cfg['sessions'];
      if (raw === undefined || raw === null) {
        return;
      }
      const arr = JSON.parse(`${raw}`) as Array<Record<string, Object>>;
      if (!Array.isArray(arr) || arr.length === 0) {
        return;
      }
      const index = JSON.parse(`${gw.getSync('hosts.index', '[]')}`) as string[];
      const existingKeys: Set<string> = new Set();
      for (const id of index) {
        const r = `${gw.getSync('host.' + id, '')}`;
        if (r.length === 0) {
          continue;
        }
        try {
          const rec = JSON.parse(r) as Record<string, Object>;
          existingKeys.add(`${rec['host'] ?? ''}:${rec['port'] ?? 22}:${rec['user'] ?? ''}`);
        } catch (e) {
        }
      }
      let added = 0;
      for (const s of arr) {
        const host = `${s['host'] ?? ''}`;
        if (host.length === 0) {
          continue;
        }
        const port = typeof s['port'] === 'number' ? s['port'] : 22;
        const user = `${s['username'] ?? ''}`;
        const key = `${host}:${port}:${user}`;
        if (existingKeys.has(key)) {
          continue;
        }
        existingKeys.add(key);
        const id = `host_${Date.now()}_${added}`;
        const rec: Record<string, Object> = {
          'id': id,
          'name': `${s['name'] ?? host}`,
          'host': host,
          'port': port,
          'user': user,
          'note': `${s['note'] ?? ''}`,
          'colorIdx': -1,
          'group': `${s['group'] ?? ''}`,
          'authMode': 'password',
          'knockEnabled': false,
          'encoding': 'utf8',
          'bootCmd': '',
          'keepalive': 0,
          'gwMode': 'direct',
          'gwResourceId': '',
          'status': 'offline',
          'latency': -1
        };
        const color = `${s['color'] ?? ''}`;
        if (color.length > 0) {
          const idx = AppTheme.tagColors().indexOf(color);
          if (idx >= 0) {
            rec['colorIdx'] = idx;
          }
        }
        gw.putSync(`host.${id}`, JSON.stringify(rec));
        index.push(id);
        added++;
      }
      if (added > 0) {
        gw.putSync('hosts.index', JSON.stringify(index));
        hilog.info(0, TAG, 'sync imported %{public}d desktop session(s)', added);
      }
    } catch (e) {
      hilog.warn(0, TAG, 'importDesktopSessions fail: %{public}s', (e as Error).message);
    }
  }

  /** 收集 gateway_cfg 内 host.<id> 键（不含 securestore 敏感字段）→ {id: recordJson} */
  private collectHosts(gw: preferences.Preferences): string {
    try {
      const ids = JSON.parse(`${gw.getSync('hosts.index', '[]')}`) as string[];
      const out: Record<string, string> = {};
      for (const id of ids) {
        const raw = `${gw.getSync('host.' + id, '')}`;
        if (raw.length > 0) {
          out[id] = raw;
        }
      }
      return JSON.stringify(out);
    } catch (e) {
      return '{}';
    }
  }

  /** 覆盖写入拉取结果（本期合并策略=直接覆盖；文案已注明，重启 App 完全生效） */
  private applySyncPayload(payload: SyncPayload): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const gw = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      const tools = preferences.getPreferencesSync(ctx, { name: 'mobile_tools' });
      const me = this.mePrefs();
      const cfg = payload.data.config;
      const kh = payload.data.knownHosts;
      // known_hosts：清现有 kh.* 后整表覆盖。
      // rev-review 修复（跨端互读）：入包键与桌面/安卓同为 'host:port' 裸键 →
      // 写回 preferences 时补 'kh.' 内部前缀；自带 'kh.' 前缀的旧自备包原样兼容；
      // 'gw.' / 'kh.gw.' 资源命名空间键不入库（本机网关资源语义）。
      const all = gw.getAllSync() as Record<string, Object>;
      for (const k of Object.keys(all)) {
        if (k.startsWith('kh.')) {
          gw.deleteSync(k);
        }
      }
      for (const k of Object.keys(kh)) {
        if (k.startsWith('gw.') || k.startsWith('kh.gw.')) {
          continue;
        }
        gw.putSync(k.startsWith('kh.') ? k : `kh.${k}`, kh[k]);
      }
      // 会话：删旧 host.* → 写新集合 → hosts.index
      let oldIds: string[] = [];
      try {
        oldIds = JSON.parse(`${gw.getSync('hosts.index', '[]')}`) as string[];
      } catch (e) {
        oldIds = [];
      }
      // 会话：C-03 改为按 host:port:user 三方合并（不再先删后写——那会丢掉本机新增会话）
      // C-03：会话按 updatedAt(mtime) + 设备名做合并（方案 §7 E4「冲突按 mtime+设备名提示合并」）
      const items = JSON.parse(this.rsOf(cfg, 'hosts.items', '{}')) as Record<string, string>;
      const remoteDevice = (payload.device !== undefined && payload.device.length > 0)
        ? payload.device : mt('mobile.me.syncUnknownDevice');
      const localIndex: string[] = JSON.parse(`${gw.getSync('hosts.index', '[]')}`) as string[];
      // key = host:port:user → 本地 id + mtime
      const localMap: Map<string, string> = new Map();   // key → id
      const localAt: Map<string, number> = new Map();    // key → updatedAt
      for (const id of localIndex) {
        const raw = `${gw.getSync('host.' + id, '')}`;
        if (raw.length === 0) {
          continue;
        }
        const r = JSON.parse(raw) as Record<string, Object>;
        const k = this.hostKeyOf(r);
        if (k.length === 0) {
          continue;
        }
        localMap.set(k, id);
        localAt.set(k, typeof r['updatedAt'] === 'number' ? r['updatedAt'] as number : 0);
      }
      const mergedIndex: string[] = [];
      const conflicts: SyncConflict[] = [];
      const handledKeys: Set<string> = new Set();
      this.pullAdded = 0;
      this.pullUpdated = 0;
      for (const rid of Object.keys(items)) {
        const raw = items[rid];
        const rec = JSON.parse(raw) as Record<string, Object>;
        const k = this.hostKeyOf(rec);
        if (k.length === 0) {
          continue;
        }
        handledKeys.add(k);
        const rAt = typeof rec['updatedAt'] === 'number' ? rec['updatedAt'] as number : 0;
        if (!localMap.has(k)) {
          // 远端独有 → 新增（保留远端 id，避免 index 重排）
          gw.putSync('host.' + rid, raw);
          mergedIndex.push(rid);
          this.pullAdded += 1;
          continue;
        }
        const lid = `${localMap.get(k)}`;
        const lAt = localAt.get(k) ?? 0;
        mergedIndex.push(lid);
        if (rAt > lAt) {
          // 远端更新 → 覆盖本地（仅覆盖非敏感字段，敏感值仍在本机 securestore）
          gw.putSync('host.' + lid, this.rekeyHost(raw, lid));
          this.pullUpdated += 1;
        } else if (rAt < lAt) {
          // 本地更新 → 保留本地，登记冲突供用户裁决
          conflicts.push({
            key: k,
            name: `${rec['name'] ?? k}`,
            localId: lid,
            localAt: lAt,
            remoteAt: rAt,
            remoteDevice: remoteDevice,
            remoteRaw: raw
          });
        }
        // 相等（含两端都无 mtime）：视为一致，跳过
      }
      // 本地独有会话保持不动（合并语义：pull 不再整表覆盖，避免丢掉本机新增）
      for (const id of localIndex) {
        if (!mergedIndex.includes(id)) {
          mergedIndex.push(id);
        }
      }
      gw.putSync('hosts.index', JSON.stringify(mergedIndex));
      // 工具 / 快捷命令 / 外观
      for (const k of SYNC_TOOL_KEYS) {
        tools.putSync(k, this.rsOf(cfg, k, '[]'));
      }
      gw.putSync('term.quickCmds', this.rsOf(cfg, 'term.quickCmds', '[]'));
      me.putSync('me.termSkin', this.rsOf(cfg, 'me.termSkin', 'dracula'));
      const fs = Number(this.rsOf(cfg, 'me.fontSize', '14'));
      if (Number.isFinite(fs) && fs >= 12 && fs <= 22) {
        me.putSync('me.fontSize', fs);
      }
      me.putSync('me.spa.host', this.rsOf(cfg, 'me.spa.host', ''));
      me.putSync('me.spa.ports', this.rsOf(cfg, 'me.spa.ports', ''));
      me.putSync('me.spa.delay', Number(this.rsOf(cfg, 'me.spa.delay', '100')));
      me.putSync('me.spa.encrypt', this.rsOf(cfg, 'me.spa.encrypt', 'false') === 'true');
      // 桌面/安卓来源的 config.sessions 数组：host:port:user 去重后并入本地会话
      // （native hosts.index/hosts.items 键仍按整表覆盖语义处理，导入在覆写后执行）
      this.importDesktopSessions(gw, cfg);
      gw.flush();
      tools.flush();
      me.flush();
      // C-03：冲突登记 → 弹层逐项裁决（非冲突项已按 mtime 自动处理：远端新覆盖、本地新保留）
      this.syncConflicts = conflicts;
      this.conflictOpen = conflicts.length > 0;
      // 广播会话版本（HostList @StorageProp 监听刷新）
      AppStorage.setOrCreate('hosts.rev', (AppStorage.get<number>('hosts.rev') ?? 0) + 1);
      this.loadAll();
    } catch (e) {
      hilog.warn(0, TAG, 'applySyncPayload fail: %{public}s', (e as Error).message);
    }
  }

  private rsOf(rec: Record<string, Object>, key: string, def: string): string {
    const v = rec[key];
    return v === undefined ? def : `${v}`;
  }

  /* ---------- C-03 同步合并助手 ---------- */

  /** 本机设备名（写进同步包，供对端冲突提示） */
  private deviceLabel(): string {
    try {
      const p = this.mePrefs();
      const custom = `${p.getSync('me.device', '')}`;
      if (custom.length > 0) {
        return custom;
      }
    } catch (e) {
    }
    return 'HarmonyOS';
  }

  /** 会话唯一键：host:port:user（与桌面/安卓去重口径一致） */
  private hostKeyOf(rec: Record<string, Object>): string {
    const host = `${rec['host'] ?? ''}`;
    if (host.length === 0) {
      return '';
    }
    const port = typeof rec['port'] === 'number' ? rec['port'] as number : 22;
    const user = `${rec['user'] ?? rec['username'] ?? ''}`;
    return `${host}:${port}:${user}`;
  }

  /** 远端记录改写成本地 id（保留时间戳，避免合并后 mtime 丢失） */
  private rekeyHost(raw: string, localId: string): string {
    try {
      const rec = JSON.parse(raw) as Record<string, Object>;
      rec['id'] = localId;
      return JSON.stringify(rec);
    } catch (e) {
      return raw;
    }
  }

  /** 逐项裁决：useRemote=true 用远端覆盖本地；false 保留本地（并打新 mtime 标记已决） */
  private resolveConflict(idx: number, useRemote: boolean): void {
    if (idx < 0 || idx >= this.syncConflicts.length) {
      return;
    }
    const c = this.syncConflicts[idx];
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const gw = preferences.getPreferencesSync(ctx, { name: PREF_GW });
      if (useRemote) {
        gw.putSync('host.' + c.localId, this.rekeyHost(c.remoteRaw, c.localId));
      } else {
        const raw = `${gw.getSync('host.' + c.localId, '')}`;
        if (raw.length > 0) {
          const rec = JSON.parse(raw) as Record<string, Object>;
          rec['updatedAt'] = Date.now();
          gw.putSync('host.' + c.localId, JSON.stringify(rec));
        }
      }
      gw.flush();
      AppStorage.setOrCreate('hosts.rev', (AppStorage.get<number>('hosts.rev') ?? 0) + 1);
    } catch (e) {
      hilog.warn(0, TAG, 'resolveConflict fail: %{public}s', (e as Error).message);
    }
    this.syncConflicts.splice(idx, 1);
    this.syncConflicts = this.syncConflicts.slice();
    if (this.syncConflicts.length === 0) {
      this.conflictOpen = false;
      this.showToast(mt('mobile.me.syncConflictsDone'));
    }
  }

  private markSyncNow(): void {
    this.syncLastAt = Date.now();
    try {
      const p = this.mePrefs();
      p.putSync('me.sync.lastAt', this.syncLastAt);
      p.flush();
    } catch (e) {
    }
  }

  private setTheme(mode: string): void {
    this.themeMode = mode;
    // 已核对 common/Theme.ets 真实签名：AppTheme.setMode(m: ThemeMode)（内存 + AppStorage
    // 广播 'appThemeMode' + gateway_cfg ui.themeMode 持久化 + 监听回调，立即生效不重启）。
    AppTheme.setMode(mode === 'dark' ? ThemeMode.Dark : ThemeMode.Light);
  }

  private setSkin(skin: string): void {
    this.termSkin = skin;
    try {
      const p = this.mePrefs();
      p.putSync('me.termSkin', skin);
      p.flush();
    } catch (e) {
    }
    this.showToast(mt('mobile.me.skinTodo'));
  }

  private stepFont(delta: number): void {
    const v = this.fontSize + delta;
    if (v < 12 || v > 22) {
      return;
    }
    this.fontSize = v;
    try {
      const p = this.mePrefs();
      p.putSync('me.fontSize', this.fontSize);
      p.flush();
    } catch (e) {
    }
  }

  private applyLang(code: string): void {
    this.langCode = code;
    try {
      const p = this.mePrefs();
      p.putSync('me.lang', code);
      p.flush();
    } catch (e) {
    }
    // i18n 收口（TODO(integration-lang) 已落地）：setLang 内存即时生效 +
    // AppStorage('ui.lang') 广播（Index 监听重建 Tab 子树刷新全部嵌入页）+
    // gateway_cfg 'ui.lang' 持久化（冷启 EntryAbility 恢复）。
    // i18n-quad 四语路由：zh-TW 不再归一 zh 简体——normalizeLang 把
    // zh-TW/zh-HK/zh-MO/zh-Hant 路由到 TW 真繁体段（zh-CN 仍归 zh 段）。
    setLang(code, getContext(this) as common.UIAbilityContext);
    this.showToast(this.langLabel(code));
  }

  /* ---------- OTA（自建 OTA 兼容：manifest 验签 → HAP 下载 → 安装指引） ----------
   * 链路（Rust 侧见 crates/easyssh-ohos/src/ota.rs）：
   *   1) otaCheck(manifestUrl, versionName, versionCode, pubkey?) → 拉 manifest、
   *      Ed25519 验签（内嵌公钥占位期可传第 4 参自测）、比对本机版本；
   *   2) otaDownload(url, sha256, filename, filesDir, onProgress) → 下载到 filesDir/ota/
   *      并做 SHA256 校验（失败清理）；
   *   3) 本页只负责展示与「安装指引」文案（hdc install 命令可复制）。
   * 应用市场上架后改为市场更新（界面文案已注明，OTA 面板仍保留给测试通道）。
   * manifest 字段与安卓 ad-ota 逐字段同构：{version,versionCode,url,sha256,notes,
   * releaseDate,signature}。 */

  /** 本机 versionName（bundleManager 实读；失败回落到 bridgeMod.version() 文本） */
  private appVersionName(): string {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return `${info.versionName}`;
    } catch (e) {
      hilog.warn(0, TAG, 'bundle versionName fail: %{public}s', (e as Error).message);
    }
    return this.versionText;
  }

  /** 本机 versionCode（失败返回 0 = Rust 侧退回 versionName 点分比较） */
  private appVersionCode(): number {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return Number(info.versionCode);
    } catch (e) {
      return 0;
    }
  }

  private otaSave(): void {
    const url = this.otaUrl.trim();
    if (url.length === 0) {
      this.showToast(mt('mobile.me.invalid'));
      return;
    }
    try {
      const p = this.mePrefs();
      p.putSync('me.ota.url', url);
      p.putSync('me.ota.pubkey', this.otaPubkey.trim());
      p.flush();
      this.otaUrl = url;
    } catch (e) {
      this.showToast(`${mt('mobile.me.invalid')}: ${(e as Error).message}`);
      return;
    }
    this.showToast(mt('mobile.me.otaSaved'));
  }

  private async checkUpdate(): Promise<void> {
    if (this.checking) {
      return;
    }
    const url = this.otaUrl.trim();
    if (url.length === 0) {
      this.showToast(mt('mobile.me.invalid'));
      return;
    }
    this.checking = true;
    try {
      const curVer = this.appVersionName();
      const curCode = this.appVersionCode();
      const pk = this.otaPubkey.trim();
      const raw: string = await bridgeMod.otaCheck(url, curVer, curCode,
        pk.length > 0 ? pk : undefined);
      const info = JSON.parse(raw) as OtaInfo;
      if (!info.updateAvailable) {
        // Rust 侧已在验签后做版本单调校验：清单版本不高于本机 → 抛 OTA_VERSION 错误（走下面 catch），
        // 所以正常路径恒为 updateAvailable=true；此分支仅兜底旧 so / 异常回包。
        this.showToast(tf('mobile.me.otaUpToDate', [info.currentVersion]));
        this.checking = false;
        return;
      }
      this.otaVersion = info.version;
      this.otaNotes = info.notes;
      this.otaReleaseDate = info.releaseDate;
      this.otaSize = Number(info.size);
      this.otaDlUrl = info.url;
      this.otaDlSha = info.sha256;
      this.otaDlName = info.filename;
      this.otaPct = 0;
      this.otaDialogOpen = true;
    } catch (e) {
      // 错误文本形如 "OTA_VERIFY|…" / "OTA_NET|…" / "OTA_ARG|…"，前缀即分类
      this.showToast(`${mt('mobile.me.checkUpdate')}: ${(e as Error).message}`);
    }
    this.checking = false;
  }

  /** 下载（进度经 NAPI TSFN "p:<bytes>:<total>" 回调）→ 成功后弹安装指引 */
  private async otaDownload(): Promise<void> {
    if (this.otaBusy) {
      return;
    }
    this.otaBusy = true;
    this.otaPct = 0;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const path: string = await bridgeMod.otaDownload(this.otaDlUrl, this.otaDlSha,
        this.otaDlName, ctx.filesDir, (err: Error | null, msg: string) => {
          if (err !== null) {
            return;
          }
          const parts: string[] = msg.split(':');
          if (parts.length === 3 && parts[0] === 'p') {
            const got = Number(parts[1]);
            const total = Number(parts[2]);
            if (total > 0) {
              this.otaPct = Math.max(0, Math.min(100, Math.floor(got * 100 / total)));
            }
          }
        });
      this.otaPath = path;
      this.otaCmd = `hdc install -r "${path}"`;
      this.otaDialogOpen = false;
      this.otaGuideOpen = true;
      this.showToast(mt('mobile.me.otaDlDone'));
    } catch (e) {
      this.showToast(`${mt('mobile.me.otaDownload')}: ${(e as Error).message}`);
    }
    this.otaBusy = false;
  }

  private otaCopyCmd(): void {
    try {
      const pb = pasteboard.getSystemPasteboard();
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.otaCmd);
      pb.setData(data).then(() => {
        this.showToast(mt('mobile.me.otaCopied'));
      }).catch((e: Error) => {
        this.showToast(`${mt('mobile.me.invalid')}: ${e.message}`);
      });
    } catch (e) {
      this.showToast(`${mt('mobile.me.invalid')}: ${(e as Error).message}`);
    }
  }

  private fmtSize(bytes: number): string {
    if (!Number.isFinite(bytes) || bytes <= 0) {
      return '—';
    }
    if (bytes >= 1024 * 1024) {
      return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
    }
    return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  }

  private langLabel(code: string): string {
    if (code === 'zh-CN') {
      return '简体中文';
    }
    if (code === 'zh-TW') {
      return '繁體中文';
    }
    if (code === 'ko') {
      return '한국어';
    }
    return 'English';
  }

  /* ---------- UI 根 ---------- */

  build() {
    Stack() {
      Column() {
        Row() {
          if (this.panel !== '') {
            Button('‹')
              .constraintSize({ minWidth: 44 })
              .height(40)
              .fontSize(18)
              .backgroundColor(AppTheme.c('bg-elevated'))
              .onClick(() => {
                this.keyDialogOpen = false;
                this.panel = '';
              })
          }
          // F-07 修复：标题必须随 this.panel 变化刷新。EText 的属性是普通成员（无 @Prop，
          // 父级更新不传播、实测标题停留首值），故此处用原生 Text 表达式绑定（maxLines/ellipsis 仍守 §5.5）。
          Text(this.panel === '' ? mt('mobile.me.title') : this.panelTitle(this.panel))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.c('text-primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: this.panel === '' ? 0 : 10 })
        }
        .width('100%')
        .height(52)
        .padding({ left: 16, right: 16 })

        if (this.panel === '') {
          this.groupList()
        } else if (this.panel === 'security') {
          this.securityPanel()
        } else if (this.panel === 'gateway') {
          this.gatewayPanel()
        } else if (this.panel === 'spa') {
          this.spaPanel()
        } else if (this.panel === 'sync') {
          this.syncPanel()
        } else if (this.panel === 'appearance') {
          this.appearancePanel()
        } else if (this.panel === 'lang') {
          this.langPanel()
        } else if (this.panel === 'ota') {
          this.otaPanel()
        } else if (this.panel === 'about') {
          this.aboutPanel()
        }
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)

      // 密钥导入对话框
      if (this.keyDialogOpen) {
        this.keyDialog()
      }

      // 启动锁 PIN 设置对话框（E3；rev-review 补接线）
      if (this.pinDialogOpen) {
        this.pinDialog()
      }
      // C-02 主密码对话框（set/change/unlock）
      if (this.mpwDialogOpen) {
        this.mpwDialog()
      }
      // C-03 同步冲突裁决弹层
      if (this.conflictOpen && this.syncConflicts.length > 0) {
        this.conflictDialog()
      }

      // OTA：新版本对话框（版本/说明/大小 → 下载进度）
      if (this.otaDialogOpen) {
        this.otaUpdateDialog()
      }

      // OTA：下载完成后的安装指引（hdc install 命令可复制）
      if (this.otaGuideOpen) {
        this.otaGuideDialog()
      }

      if (this.toast.length > 0) {
        Column() {
          Text(this.toast).fontSize(13).fontColor(AppTheme.c('bg-primary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .backgroundColor(AppTheme.c('accent-text'))
            .borderRadius(10)
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.End)
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.c('bg-secondary'))
  }

  private panelTitle(p: string): string {
    if (p === 'security') {
      return mt('mobile.me.secGroup');
    }
    if (p === 'gateway') {
      return mt('mobile.me.gateway');
    }
    if (p === 'spa') {
      return mt('mobile.me.spa');
    }
    if (p === 'sync') {
      return mt('mobile.me.sync');
    }
    if (p === 'appearance') {
      return mt('mobile.me.pgAppearance');
    }
    if (p === 'lang') {
      return mt('mobile.me.lang');
    }
    if (p === 'ota') {
      return mt('mobile.me.otaServer');
    }
    return mt('mobile.me.about');
  }

  /* ---------- 分组列表 ---------- */

  @Builder
  groupList() {
    Scroll() {
      Column() {
        this.groupHeader(mt('mobile.me.secGroup'))
        this.toggleRow(mt('mobile.me.appLock'), mt('mobile.me.appLockSub'), 'appLock', (on: boolean) => {
          this.toggleAppLock(on);
        })
        this.navRow('keys', (): void => {
          this.panel = 'security';
        })
        this.navRow('kh', (): void => {
          this.panel = 'security';
        })

        this.groupHeader(mt('mobile.me.connGroup'))
        this.navRow('gateway', (): void => {
          this.loadGwForm();
          this.panel = 'gateway';
        })
        this.navRow('spa', (): void => {
          this.panel = 'spa';
        })
        this.navRow('sync', (): void => {
          this.panel = 'sync';
        })

        this.groupHeader(mt('mobile.me.appGroup'))
        this.navRow('appearance', (): void => {
          this.panel = 'appearance';
        })
        this.navRow('lang', (): void => {
          this.panel = 'lang';
        })

        this.groupHeader(mt('mobile.me.upGroup'))
        this.navRow('ota', (): void => {
          this.panel = 'ota';
        })
        this.navRow('version', (): void => {
          this.panel = 'about';
        })
        this.navRow('feedback', (): void => {
          this.panel = 'about';
        })
        this.navRow('about', (): void => {
          this.panel = 'about';
        })

        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }

  @Builder
  groupHeader(text: string) {
    EText({ content: text, fsize: 12, weight: FontWeight.Medium, color: AppTheme.c('accent-text'), lines: 1 })
      .width('100%')
      .margin({ top: 18, bottom: 6 })
  }

  /**
   * B（v5.3.9）：设置行文案唯一读取点。形参只有行键（常量 'keys'/'kh'/'sync'…），
   * 标题/副标题在 Builder 内按键直接读 @State（khList.length / syncLastAt / langCode /
   * otaUrl / versionText 等），不再把状态派生文案按值传给 @Builder。
   */
  private navTitle(key: string): string {
    if (key === 'keys') {
      return mt('mobile.me.keys');
    }
    if (key === 'kh') {
      return mt('mobile.me.kh');
    }
    if (key === 'gateway') {
      return mt('mobile.me.gateway');
    }
    if (key === 'spa') {
      return mt('mobile.me.spa');
    }
    if (key === 'sync') {
      return mt('mobile.me.sync');
    }
    if (key === 'appearance') {
      return mt('mobile.me.pgAppearance');
    }
    if (key === 'lang') {
      return mt('mobile.me.lang');
    }
    if (key === 'ota') {
      return mt('mobile.me.otaServer');
    }
    if (key === 'version') {
      return `${mt('mobile.me.version')} · ${this.versionText.length > 0 ? this.versionText : '—'}`;
    }
    if (key === 'feedback') {
      return mt('mobile.me.feedback');
    }
    return mt('mobile.me.about');
  }

  /** B：副标题读取点（与 navTitle 同键）。 */
  private navSub(key: string): string {
    if (key === 'keys') {
      return mt('mobile.me.keysSub');
    }
    if (key === 'kh') {
      return `${mt('mobile.me.khSub')} · ${this.khList.length}`;
    }
    if (key === 'gateway') {
      return mt('mobile.me.gatewaySub');
    }
    if (key === 'spa') {
      return mt('mobile.me.spaSub');
    }
    if (key === 'sync') {
      return `${mt('mobile.me.syncSub')} · ${mt('mobile.me.syncLast')}: ${this.syncLastAt > 0 ? fmtTime2(this.syncLastAt) : mt('mobile.me.syncNever')}`;
    }
    if (key === 'appearance') {
      return mt('mobile.me.appearanceSub');
    }
    if (key === 'lang') {
      return `${mt('mobile.me.langSub')} · ${this.langLabel(this.langCode)}`;
    }
    if (key === 'ota') {
      return this.otaUrl;
    }
    if (key === 'version') {
      return mt('mobile.me.otaServerSub');
    }
    if (key === 'feedback') {
      return mt('mobile.me.fbTodo');
    }
    return mt('mobile.me.aboutSub');
  }

  /** B：navRow(key, onTap) —— 形参只剩常量行键与回调；文案在 Builder 内读 @State。
   *  文案用原生 Text（EText 的形参是普通字段，按值传入不会随状态刷新；
   *  这里必须随 khList/syncLastAt/langCode/otaUrl/versionText 变化，故内联 Text，
   *  maxLines + ellipsis 仍按 §5.5 显式设置，视觉与 EText 等价）。 */
  @Builder
  navRow(key: string, onTap: () => void) {
    Row() {
      Column() {
        Text(this.navTitle(key))
          .fontSize(14)
          .fontColor(AppTheme.c('text-primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.navSub(key))
          .fontSize(11)
          .fontColor(AppTheme.c('text-secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      EText({ content: '›', fsize: 16, color: AppTheme.c('text-muted'), lines: 1, fullWidth: false })
        .margin({ left: 8 })
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .margin({ top: 4 })
    .borderRadius(12)
    .backgroundColor(AppTheme.c('bg-elevated'))
    .onClick(() => {
      onTap();
    })
  }

  /**
   * N-1：开关态唯一读取点。@Builder 不再接收 isOn 值快照，改为在 Builder 内
   * 按 kind（常量标识）直接读 @State appLockOn / spaEncrypt。
   */
  private toggleOn(kind: string): boolean {
    return kind === 'spaEncrypt' ? this.spaEncrypt : this.appLockOn;
  }

  /**
   * N-1（2026-12-12）：toggleRow(title, sub, kind, onChange) —— 形参只剩常量与回调。
   * ArkUI 按值传参会把 boolean 快照钉在 Builder 节点上：appLockOn 被程序性改写
   * （PIN 设置成功、口令校验失败复位等）或 spaEncrypt 变更后开关不跟随。
   * 因此 isOn 改为在 Builder 内直接读 this.toggleOn(kind)（即 @State 本体）；
   * kind 是常量标识（'appLock' | 'spaEncrypt'），只用于选状态与日志。
   */
  @Builder
  toggleRow(title: string, sub: string, kind: string, onChange: (on: boolean) => void) {
    Row() {
      Column() {
        EText({ content: title, fsize: 14, color: AppTheme.c('text-primary'), lines: 2 })
          .width('100%')
        EText({ content: sub, fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
          .width('100%')
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.toggleOn(kind) })
        .selectedColor(AppTheme.c('accent-strong'))
        .onChange((on: boolean) => {
          onChange(on);
        })
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .margin({ top: 4 })
    .borderRadius(12)
    .backgroundColor(AppTheme.c('bg-elevated'))
  }

  /* ---------- 通用 ---------- */

  @Builder
  fieldLabel2(label: string) {
    EText({ content: label, fsize: 12, color: AppTheme.c('text-secondary'), lines: 2 })
      .width('100%')
      .margin({ top: 10, bottom: 4 })
  }

  /**
   * B（v5.3.9）：输入框受控值唯一读取点。形参只有字段键（常量），Builder 内按键直接读
   * 对应 @State，避免 TextInput 的 text 变成按值快照（状态回填时不刷新）。
   */
  private inputValue(field: string): string {
    if (field === 'keyName') {
      return this.keyName;
    }
    if (field === 'gwBase') {
      return this.gwBase;
    }
    if (field === 'gwToken') {
      return this.gwToken;
    }
    if (field === 'gwUser') {
      return this.gwUser;
    }
    if (field === 'gwPass') {
      return this.gwPass;
    }
    if (field === 'gwResource') {
      return this.gwResource;
    }
    if (field === 'gwOtp') {
      return this.gwOtp;
    }
    if (field === 'spaHost') {
      return this.spaHost;
    }
    if (field === 'spaPorts') {
      return this.spaPorts;
    }
    if (field === 'spaDelay') {
      return this.spaDelay;
    }
    if (field === 'spaKey') {
      return this.spaKey;
    }
    if (field === 'davUrl') {
      return this.davUrl;
    }
    if (field === 'davUser') {
      return this.davUser;
    }
    if (field === 'davPass') {
      return this.davPass;
    }
    if (field === 'davPassphrase') {
      return this.davPassphrase;
    }
    if (field === 'otaUrl') {
      return this.otaUrl;
    }
    return this.otaPubkey;
  }

  /** B：input2(placeholder, field, onChange) —— 形参只剩常量占位/字段键与回调。 */
  @Builder
  input2(placeholder: string, field: string, onChange: (v: string) => void) {
    TextInput({ text: this.inputValue(field), placeholder: placeholder })
      .width('100%')
      .height(44)
      .fontSize(14)
      .backgroundColor(AppTheme.c('bg-primary'))
      .onChange((v: string) => {
        onChange(v);
      })
  }

  @Builder
  btn2(label: string, bg: string, onTap: () => void) {
    // F-19 修复：Button 在该页真机点击不触发（同页 navRow 的 Row.onClick 正常），
    // 改为 Row+Text 可点块（圆角底 + 居中文字，视觉等价），与 navRow 走同一可靠路径。
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center)
    }
    .constraintSize({ minWidth: 100, minHeight: 44 })
    .padding({ left: 16, right: 16 })
    .borderRadius(10)
    .backgroundColor(bg)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      onTap();
    })
  }

  /** B：私钥「生成」按钮 —— 文案随 @State keyGenBusy 变化，故用无参 Builder，
   *  文案在 Builder 内直接读状态（原写法把 `keyGenBusy ? 生成中 : 生成` 按值传给 btn2，
   *  生成期间文案不刷新）。样式与 btn2 一致（Row+Text 可点块，F-19 可靠路径）。 */
  @Builder
  keyGenBtn() {
    Row() {
      Text(this.keyGenBusy ? mt('mobile.me.checking') : mt('mobile.me.keyGen'))
        .fontSize(13)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center)
    }
    .constraintSize({ minWidth: 100, minHeight: 44 })
    .padding({ left: 16, right: 16 })
    .borderRadius(10)
    .backgroundColor('#1E3A8A')
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.generateKey();
    })
  }

  @Builder
  note2(text: string) {
    Row() {
      EText({ content: text, fsize: 11, color: AppTheme.c('text-secondary'), lines: 3 })
    }
    .width('100%')
    .padding(10)
    .borderRadius(8)
    .backgroundColor(AppTheme.c('bg-elevated'))
    .margin({ top: 8 })
  }

  /* ---------- 安全子面板 ---------- */

  @Builder
  securityPanel() {
    Scroll() {
      Column() {
        // C-02：主密码（与桌面同源 Argon2id wrap:v3）——启动锁的根口令，PIN 由它派生
        Row() {
          EText({ content: mt('mobile.me.mpw'), fsize: 13, weight: FontWeight.Medium, color: AppTheme.c('text-primary'), lines: 1 })
            .layoutWeight(1)
          Text(this.mpwSet
            ? (this.mpwUnlocked ? mt('mobile.me.mpwOn') : mt('mobile.me.mpwNotUnlocked'))
            : mt('mobile.me.mpwOff'))
            .fontSize(12)
            .fontColor(this.mpwSet ? AppTheme.c('accent-text') : AppTheme.c('text-muted'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.End)
        }
        .width('100%')
        .height(56)

        if (!this.mpwSet) {
          this.btn2(mt('mobile.me.mpwSet'), AppTheme.c('accent-strong'), (): void => {
            this.openMpwDialog('set');
          })
        } else {
          if (!this.mpwUnlocked) {
            this.btn2(mt('mobile.me.mpwUnlock'), '#1E3A8A', (): void => {
              this.openMpwDialog('unlock');
            })
          } else {
            this.btn2(mt('mobile.me.mpwLockNow'), '#7F1D1D', (): void => {
              this.lockMasterpw();
            })
          }
          this.btn2(mt('mobile.me.mpwChange'), '#334155', (): void => {
            this.openMpwDialog('change');
          })
        }
        this.note2(mt('mobile.me.mpwSub'))

        this.toggleRow(mt('mobile.me.appLock'), mt('mobile.me.appLockSub'), 'appLock', (on: boolean) => {
          this.toggleAppLock(on);
        })
        this.note2(mt('mobile.me.appLockSub'))

        EText({ content: mt('mobile.me.keys'), fsize: 13, weight: FontWeight.Medium, color: AppTheme.c('text-primary'), lines: 1 })
          .width('100%')
          .margin({ top: 16, bottom: 4 })
        this.btn2(mt('mobile.me.keyImport'), AppTheme.c('accent-strong'), (): void => {
          this.keyDialogOpen = true;
        })
        this.keyGenBtn()
        if (this.keys.length === 0) {
          EText({ content: mt('mobile.me.empty'), fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
            .width('100%')
            .margin({ top: 8 })
        } else {
          ForEach(this.keys, (k: MeKey, idx: number) => {
            Row() {
              Column() {
                EText({ content: k.name, fsize: 14, color: AppTheme.c('text-primary'), lines: 1 })
                EText({ content: k.algo, fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Button(mt('mobile.me.del'))
                .constraintSize({ minWidth: 56 })
                .height(40)
                .fontSize(12)
                .backgroundColor('#7F1D1D')
                .onClick(() => {
                  this.deleteKey(idx);
                })
            }
            .width('100%')
            .height(56)
            .padding({ left: 12, right: 8 })
            .margin({ top: 4 })
            .borderRadius(12)
            .backgroundColor(AppTheme.c('bg-elevated'))
          }, (k: MeKey) => k.id)
        }
        this.note2(mt('mobile.me.keyTodo'))

        Row() {
          EText({ content: mt('mobile.me.kh'), fsize: 13, weight: FontWeight.Medium, color: AppTheme.c('text-primary'), lines: 1 })
            .layoutWeight(1)
          Button(mt('mobile.me.khClear'))
            .constraintSize({ minWidth: 72 })
            .height(36)
            .fontSize(12)
            .backgroundColor('#7F1D1D')
            .onClick(() => {
              for (let i = 0; i < this.khList.length; i++) {
                this.deleteKh(this.khList[i].key);
              }
            })
        }
        .width('100%')
        .margin({ top: 16 })
        if (this.khList.length === 0) {
          EText({ content: mt('mobile.me.khEmpty'), fsize: 12, color: AppTheme.c('text-muted'), lines: 2 })
            .width('100%')
            .margin({ top: 8 })
        } else {
          ForEach(this.khList, (e: KhEntry, idx: number) => {
            Row() {
              Column() {
                EText({ content: e.key.substring(3), fsize: 13, color: AppTheme.c('text-primary'), lines: 1 })
                EText({ content: e.fp, fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Button(mt('mobile.me.del'))
                .constraintSize({ minWidth: 56 })
                .height(40)
                .fontSize(12)
                .backgroundColor('#334155')
                .onClick(() => {
                  this.deleteKh(this.khList[idx].key);
                })
            }
            .width('100%')
            .height(56)
            .padding({ left: 12, right: 8 })
            .margin({ top: 4 })
            .borderRadius(12)
            .backgroundColor(AppTheme.c('bg-elevated'))
          }, (e: KhEntry) => e.key)
        }
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }

  @Builder
  keyDialog() {
    Column() {
      Blank()
      Column() {
        EText({ content: mt('mobile.me.keyImport'), fsize: 15, weight: FontWeight.Bold, color: AppTheme.c('text-primary'), lines: 1 })
          .width('100%').padding({ left: 18, right: 18, top: 16, bottom: 4 })
        this.fieldLabel2(mt('mobile.me.keyName'))
        Column() {
          this.input2(mt('mobile.me.keyName'), 'keyName', (v: string) => {
            this.keyName = v;
          })
        }
        .width('100%')
        .padding({ left: 18, right: 18 })
        this.fieldLabel2(mt('mobile.me.keyText'))
        Column() {
          TextArea({ text: this.keyText, placeholder: mt('mobile.me.keyText') })
            .width('100%')
            .height(120)
            .fontSize(12)
            .backgroundColor(AppTheme.c('bg-primary'))
            .onChange((v: string) => {
              this.keyText = v;
            })
        }
        .width('100%')
        .padding({ left: 18, right: 18 })
        Row() {
          Button(mt('mobile.me.cancel'))
            .constraintSize({ minWidth: 96 })
            .height(44)
            .backgroundColor('#334155')
            .onClick(() => {
              this.keyDialogOpen = false;
            })
          Button(mt('mobile.me.keyAdd'))
            .constraintSize({ minWidth: 96 })
            .height(44)
            .margin({ left: 12 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .onClick(() => {
              this.importKey();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ left: 18, right: 18, top: 12, bottom: 14 })
      }
      .width('86%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(14)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
    .onClick(() => {
      this.keyDialogOpen = false;
    })
  }

  /** 启动锁 PIN 设置对话框（6 位数字，两遍确认；与 Lock.ets PIN_LEN=6 对齐） */
  @Builder
  pinDialog() {
    Column() {
      Blank()
      Column() {
        EText({
          content: mt('mobile.me.setPinTitle'), fsize: 15, weight: FontWeight.Bold,
          color: AppTheme.c('text-primary'), lines: 1
        })
          .width('100%').padding({ left: 18, right: 18, top: 16, bottom: 4 })
        this.fieldLabel2(mt('mobile.me.setPinPh'))
        Column() {
          TextInput({ text: this.pin1, placeholder: mt('mobile.me.setPinPh') })
            .type(InputType.Number)
            .maxLength(6)
            .onChange((v: string) => {
              this.pin1 = v;
            })
            .width('100%')
            .height(42)
            .fontSize(14)
            .backgroundColor(AppTheme.c('bg-primary'))
            .fontColor(AppTheme.c('text-primary'))
        }
        .width('100%')
        .padding({ left: 18, right: 18 })
        this.fieldLabel2(mt('mobile.me.setPinConfirm'))
        Column() {
          TextInput({ text: this.pin2, placeholder: mt('mobile.me.setPinConfirm') })
            .type(InputType.Number)
            .maxLength(6)
            .onChange((v: string) => {
              this.pin2 = v;
            })
            .width('100%')
            .height(42)
            .fontSize(14)
            .backgroundColor(AppTheme.c('bg-primary'))
            .fontColor(AppTheme.c('text-primary'))
        }
        .width('100%')
        .padding({ left: 18, right: 18 })
        if (this.pinMsg.length > 0) {
          Text(this.pinMsg).fontSize(12).fontColor(AppTheme.c('danger')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .padding({ left: 18, right: 18, top: 6 })
        }
        Row() {
          Button(mt('mobile.me.cancel'))
            .constraintSize({ minWidth: 96 })
            .height(44)
            .backgroundColor(AppTheme.c('bg-secondary'))
            .fontColor(AppTheme.c('text-secondary'))
            .onClick(() => {
              this.pinDialogOpen = false;
            })
          Button(mt('mobile.me.pinSave'))
            .constraintSize({ minWidth: 96 })
            .height(44)
            .margin({ left: 12 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .fontColor(AppTheme.c('bg-primary'))
            .onClick(() => {
              this.pinDialogSave();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ left: 18, right: 18, top: 12, bottom: 14 })
      }
      .width('86%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(14)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
    .onClick(() => {
      this.pinDialogOpen = false;
    })
  }

  /* ---------- C-02 主密码对话框（set / change / unlock 三态复用） ---------- */
  @Builder
  mpwDialog() {
    Column() {
      Blank()
      Column() {
        Text(this.mpwMode === 'set' ? mt('mobile.me.mpwSet')
          : (this.mpwMode === 'change' ? mt('mobile.me.mpwChange') : mt('mobile.me.mpwUnlock')))
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor(AppTheme.c('text-primary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%').padding({ left: 18, right: 18, top: 16, bottom: 4 })
        // F-26 修复：解锁模式只保留一个输入框（绑 mpwNew），否则用户填进 mpwOld 而校验读 mpwNew → 永远「密码错误」
        if (this.mpwMode === 'change') {
          this.fieldLabel2(mt('mobile.me.mpwOld'))
          Column() {
            TextInput({ text: this.mpwOld, placeholder: mt('mobile.me.mpwOld') })
              .type(InputType.Password)
              .onChange((v: string) => {
                this.mpwOld = v;
              })
              .width('100%').height(42).fontSize(14)
              .backgroundColor(AppTheme.c('bg-primary')).fontColor(AppTheme.c('text-primary'))
          }
          .width('100%').padding({ left: 18, right: 18 })
        }
        // B：字段标题随 @State mpwMode 变化，内联原生 Text（不再按值传给 fieldLabel2）
        Text(this.mpwMode === 'unlock' ? mt('mobile.me.mpwPh') : mt('mobile.me.mpwNew'))
          .fontSize(12)
          .fontColor(AppTheme.c('text-secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 10, bottom: 4 })
        Column() {
          TextInput({
            text: this.mpwNew,
            placeholder: this.mpwMode === 'unlock' ? mt('mobile.me.mpwPh') : mt('mobile.me.mpwNew')
          })
            .type(InputType.Password)
            .onChange((v: string) => {
              this.mpwNew = v;
            })
            .width('100%').height(42).fontSize(14)
            .backgroundColor(AppTheme.c('bg-primary')).fontColor(AppTheme.c('text-primary'))
        }
        .width('100%').padding({ left: 18, right: 18 })
        if (this.mpwMode !== 'unlock') {
          this.fieldLabel2(mt('mobile.me.mpwConfirm'))
          Column() {
            TextInput({ text: this.mpwNew2, placeholder: mt('mobile.me.mpwConfirm') })
              .type(InputType.Password)
              .onChange((v: string) => {
                this.mpwNew2 = v;
              })
              .width('100%').height(42).fontSize(14)
              .backgroundColor(AppTheme.c('bg-primary')).fontColor(AppTheme.c('text-primary'))
          }
          .width('100%').padding({ left: 18, right: 18 })
        }
        if (this.mpwMsg.length > 0) {
          Text(this.mpwMsg).fontSize(12).fontColor(AppTheme.c('danger'))
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%').padding({ left: 18, right: 18, top: 6 })
        }
        Row() {
          Button(mt('mobile.me.cancel'))
            .constraintSize({ minWidth: 96 }).height(44)
            .backgroundColor(AppTheme.c('bg-secondary')).fontColor(AppTheme.c('text-secondary'))
            .onClick(() => {
              this.mpwDialogOpen = false;
            })
          Button(mt('mobile.me.save'))
            .constraintSize({ minWidth: 96 }).height(44).margin({ left: 12 })
            .backgroundColor(AppTheme.c('accent-strong')).fontColor(AppTheme.c('bg-primary'))
            .onClick(() => {
              this.mpwSave();
            })
        }
        .width('100%').justifyContent(FlexAlign.End)
        .padding({ left: 18, right: 18, top: 12, bottom: 14 })
      }
      .width('86%').backgroundColor(AppTheme.c('bg-elevated')).borderRadius(14)
    }
    .width('100%').height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
    .onClick(() => {
      this.mpwDialogOpen = false;
    })
  }



  /* ---------- C-03 同步冲突裁决弹层（mtime + 设备名提示） ---------- */
  @Builder
  conflictDialog() {
    Column() {
      Blank()
      Column() {
        Text(tf('mobile.me.syncConflictTitle', [String(this.syncConflicts.length)]))
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor(AppTheme.c('text-primary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%').padding({ left: 18, right: 18, top: 16, bottom: 4 })
        EText({
          content: mt('mobile.me.syncConflictSub'), fsize: 11,
          color: AppTheme.c('text-secondary'), lines: 2
        })
          .width('100%').padding({ left: 18, right: 18, bottom: 6 })
        List() {
          ForEach(this.syncConflicts, (c: SyncConflict, idx: number) => {
            ListItem() {
              Column() {
                Text(c.name).fontSize(14).fontColor(AppTheme.c('text-primary'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(c.key).fontSize(11).fontColor(AppTheme.c('text-muted'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Row() {
                  Text(tf('mobile.me.syncLocalSide', [fmtTime2(c.localAt)]))
                    .fontSize(10).fontColor(AppTheme.c('accent-text'))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  Text(tf('mobile.me.syncRemoteSide', [c.remoteDevice, fmtTime2(c.remoteAt)]))
                    .fontSize(10).fontColor(AppTheme.c('warning'))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1).textAlign(TextAlign.End)
                }
                .width('100%').margin({ top: 2 })
                Row() {
                  Button(mt('mobile.me.syncKeepLocal'))
                    .constraintSize({ minWidth: 96 }).height(40).fontSize(12)
                    .backgroundColor('#334155').fontColor(AppTheme.c('text-primary'))
                    .onClick(() => {
                      this.resolveConflict(idx, false);
                    })
                  Button(mt('mobile.me.syncUseRemote'))
                    .constraintSize({ minWidth: 96 }).height(40).fontSize(12).margin({ left: 10 })
                    .backgroundColor('#1E3A8A').fontColor(AppTheme.c('text-primary'))
                    .onClick(() => {
                      this.resolveConflict(idx, true);
                    })
                }
                .width('100%').justifyContent(FlexAlign.End).margin({ top: 6 })
              }
              .width('100%')
              .padding(10)
              .margin({ bottom: 6 })
              .borderRadius(12)
              .backgroundColor(AppTheme.c('bg-primary'))
            }
          }, (c: SyncConflict) => c.key)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12 })
        .scrollBar(BarState.Auto)

        Row() {
          Button(mt('mobile.me.syncLater'))
            .constraintSize({ minWidth: 96 }).height(44)
            .backgroundColor(AppTheme.c('bg-secondary')).fontColor(AppTheme.c('text-secondary'))
            .onClick(() => {
              this.conflictOpen = false; // 保留现状，冲突项已默认保本地
            })
        }
        .width('100%').justifyContent(FlexAlign.End)
        .padding({ left: 18, right: 18, top: 10, bottom: 14 })
      }
      .width('90%').height('70%')
      .backgroundColor(AppTheme.c('bg-elevated')).borderRadius(14)
    }
    .width('100%').height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
  }


  /* ---------- 网关子面板（复用 GatewayApi 表单语义与 ConfigPage 同键存储） ---------- */
  @Builder
  gatewayPanel() {
    Scroll() {
      Column() {
        this.fieldLabel2(mt('mobile.me.gwAuth'))
        Row() {
          this.authChip(mt('mobile.me.gwAuthToken'), 'token')
          this.authChip(mt('mobile.me.gwAuthUserpass'), 'userpass')
        }
        .width('100%')
        this.fieldLabel2(mt('mobile.me.gwBase'))
        this.input2('https://easyssh.cn', 'gwBase', (v: string) => {
          this.gwBase = v;
        })
        if (this.gwAuth === 'token') {
          this.fieldLabel2(mt('mobile.me.gwToken'))
          this.input2(mt('mobile.me.gwToken'), 'gwToken', (v: string) => {
            this.gwToken = v;
          })
        } else {
          this.fieldLabel2(mt('mobile.me.gwUser'))
          this.input2(mt('mobile.me.gwUser'), 'gwUser', (v: string) => {
            this.gwUser = v;
          })
          this.fieldLabel2(mt('mobile.me.gwPass'))
          this.input2(mt('mobile.me.gwPass'), 'gwPass', (v: string) => {
            this.gwPass = v;
          })
        }
        this.fieldLabel2(mt('mobile.me.gwResource'))
        this.input2('ssh-jump01', 'gwResource', (v: string) => {
          this.gwResource = v;
        })
        this.fieldLabel2(mt('mobile.me.gwOtp'))
        this.input2('123456', 'gwOtp', (v: string) => {
          this.gwOtp = v;
        })
        Row() {
          Button(this.gwTesting ? mt('mobile.me.checking') : mt('mobile.me.gwTest'))
            .constraintSize({ minWidth: 110 })
            .height(44)
            .layoutWeight(1)
            .enabled(!this.gwTesting)
            .backgroundColor('#1E3A8A')
            .onClick(() => {
              this.testGw();
            })
          Button(mt('mobile.me.gwSave'))
            .constraintSize({ minWidth: 110 })
            .height(44)
            .layoutWeight(1)
            .margin({ left: 10 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .onClick(() => {
              this.saveGw();
            })
        }
        .width('100%')
        .margin({ top: 12 })
        this.note2(mt('mobile.me.gwSaved'))
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }

  @Builder
  authChip(label: string, val: string) {
    Button(label)
      .constraintSize({ minWidth: 120 })
      .height(40)
      .fontSize(13)
      .layoutWeight(1)
      .backgroundColor(this.gwAuth === val ? AppTheme.c('accent-strong') : '#334155')
      .margin({ right: 6 })
      .onClick(() => {
        this.gwAuth = val;
      })
  }

  /* ---------- SPA 默认参数 ---------- */

  @Builder
  spaPanel() {
    Scroll() {
      Column() {
        this.fieldLabel2(mt('mobile.me.spaHost'))
        this.input2('gw.example.com', 'spaHost', (v: string) => {
          this.spaHost = v;
        })
        this.fieldLabel2(mt('mobile.me.spaPorts'))
        this.input2('60000,60001,60002', 'spaPorts', (v: string) => {
          this.spaPorts = v;
        })
        this.fieldLabel2(mt('mobile.me.spaDelay'))
        this.input2('100', 'spaDelay', (v: string) => {
          this.spaDelay = v;
        })
        this.fieldLabel2(mt('mobile.me.spaKey'))
        this.input2(mt('mobile.me.spaKey'), 'spaKey', (v: string) => {
          this.spaKey = v;
        })
        this.toggleRow(mt('mobile.me.spaEncrypt'), '', 'spaEncrypt', (on: boolean) => {
          this.spaEncrypt = on;
        })
        Row() {
          this.btn2(mt('mobile.me.spaSaved'), AppTheme.c('accent-strong'), (): void => {
            this.saveSpa();
          })
        }
        .width('100%')
        .margin({ top: 12 })
        this.note2(mt('mobile.me.spaSub'))
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }

  /* ---------- 备份与同步（WebDAV，E4） ---------- */

  @Builder
  syncPanel() {
    Scroll() {
      Column() {
        this.fieldLabel2(mt('mobile.me.syncUrl'))
        this.input2('https://dav.example.com/easyssh/', 'davUrl', (v: string) => {
          this.davUrl = v;
        })
        this.fieldLabel2(mt('mobile.me.syncUser'))
        this.input2(mt('mobile.me.syncUser'), 'davUser', (v: string) => {
          this.davUser = v;
        })
        this.fieldLabel2(mt('mobile.me.syncPass'))
        this.input2(mt('mobile.me.syncPass'), 'davPass', (v: string) => {
          this.davPass = v;
        })
        this.fieldLabel2(mt('mobile.me.passphrase'))
        this.input2(mt('mobile.me.passphrasePh'), 'davPassphrase', (v: string) => {
          this.davPassphrase = v;
        })
        Row() {
          Button(mt('mobile.me.syncSave'))
            .constraintSize({ minWidth: 100 })
            .height(44)
            .layoutWeight(1)
            .backgroundColor('#334155')
            .onClick(() => {
              this.saveSync();
            })
          Button(this.syncBusy === 'push' ? mt('mobile.me.checking') : mt('mobile.me.syncPush'))
            .constraintSize({ minWidth: 100 })
            .height(44)
            .layoutWeight(1)
            .margin({ left: 10 })
            .backgroundColor('#14532D')
            .onClick(() => {
              this.webdavTransfer('push');
            })
          Button(this.syncBusy === 'pull' ? mt('mobile.me.checking') : mt('mobile.me.syncPull'))
            .constraintSize({ minWidth: 100 })
            .height(44)
            .layoutWeight(1)
            .margin({ left: 10 })
            .backgroundColor('#1E3A8A')
            .onClick(() => {
              this.webdavTransfer('pull');
            })
        }
        .width('100%')
        .margin({ top: 12 })
        Row() {
          EText({ content: `${mt('mobile.me.syncLast')}:`, fsize: 13, color: AppTheme.c('text-secondary'), lines: 1 })
          Text(this.syncLastAt > 0 ? fmtTime2(this.syncLastAt) : mt('mobile.me.syncNever')).fontSize(13).fontColor(AppTheme.c('text-primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 8 })
            .layoutWeight(1)
        }
        .width('100%')
        .margin({ top: 12 })
        this.note2(mt('mobile.me.syncTodo'))
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }

  /* ---------- 外观（主题/皮肤/字号） ---------- */

  @Builder
  appearancePanel() {
    Scroll() {
      Column() {
        this.fieldLabel2(mt('mobile.me.themeSet'))
        Row() {
          Button(mt('mobile.me.pgThemeDark'))
            .constraintSize({ minWidth: 110 })
            .height(44)
            .layoutWeight(1)
            .backgroundColor(this.themeMode === 'dark' ? AppTheme.c('accent-strong') : '#334155')
            .onClick(() => {
              this.setTheme('dark');
            })
          Button(mt('mobile.me.pgThemeLight'))
            .constraintSize({ minWidth: 110 })
            .height(44)
            .layoutWeight(1)
            .margin({ left: 10 })
            .backgroundColor(this.themeMode === 'light' ? AppTheme.c('accent-strong') : '#334155')
            .onClick(() => {
              this.setTheme('light');
            })
        }
        .width('100%')
        this.note2(mt('mobile.me.themeTodo'))

        this.fieldLabel2(mt('mobile.me.skin'))
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(TERM_SKINS, (s: string) => {
            Button(this.skinLabel(s))
              .constraintSize({ minWidth: 96 })
              .height(40)
              .fontSize(12)
              .backgroundColor(this.termSkin === s ? AppTheme.c('accent-strong') : '#334155')
              .margin({ right: 8, top: 4 })
              .onClick(() => {
                this.setSkin(s);
              })
          }, (s: string) => s)
        }
        .width('100%')
        this.note2(mt('mobile.me.skinTodo'))

        this.fieldLabel2(mt('mobile.me.fontSize'))
        Row() {
          Button('A-')
            .constraintSize({ minWidth: 56 })
            .height(44)
            .backgroundColor('#334155')
            .onClick(() => {
              this.stepFont(-2);
            })
          Text(`${this.fontSize}`).fontSize(16).fontColor(AppTheme.c('text-primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
            .width(48)
          Button('A+')
            .constraintSize({ minWidth: 56 })
            .height(44)
            .backgroundColor('#334155')
            .onClick(() => {
              this.stepFont(2);
            })
          Blank()
        }
        .width('100%')
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }

  private skinLabel(s: string): string {
    if (s === 'dracula') {
      return mt('mobile.me.skinDracula');
    }
    if (s === 'pure') {
      return mt('mobile.me.skinPure');
    }
    if (s === 'solar') {
      return mt('mobile.me.skinSolar');
    }
    if (s === 'light') {
      return mt('mobile.me.skinLight');
    }
    return mt('mobile.me.skinMatrix');
  }

  /* ---------- 语言 ---------- */

  @Builder
  langPanel() {
    Scroll() {
      Column() {
        ForEach(LANG_CODES, (code: string) => {
          Row() {
            // F-06 修复（终版）：Row 内 Text + 条件渲染兄弟节点（●）时 layoutWeight 分配异常导致
            // 选中行文字塌陷。改为单节点 Text+Span 富文本：文字与圆点同节点内，无布局竞争。
            Text() {
              Span(this.langLabel(code))
                .fontSize(14)
                .fontColor(this.langCode === code ? AppTheme.c('accent-text') : AppTheme.c('text-primary'))
              if (this.langCode === code) {
                Span('  ●')
                  .fontSize(14)
                  .fontColor(AppTheme.c('accent-text'))
              }
            }
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .height(56)
          .padding({ left: 12, right: 12 })
          .margin({ top: 4 })
          .borderRadius(12)
          .backgroundColor(AppTheme.c('bg-elevated'))
          .onClick(() => {
            this.applyLang(code);
          })
        }, (code: string) => code)
        this.note2(mt('mobile.me.langSub'))
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }

  /* ---------- OTA 服务（清单地址 / 联调公钥） ---------- */

  @Builder
  otaPanel() {
    Scroll() {
      Column() {
        this.fieldLabel2(mt('mobile.me.otaUrl'))
        this.input2(OTA_MANIFEST_DEFAULT, 'otaUrl', (v: string) => {
          this.otaUrl = v;
        })
        this.note2(mt('mobile.me.otaServerSub'))

        this.fieldLabel2(mt('mobile.me.otaPubkey'))
        this.input2(mt('mobile.me.otaPubkey'), 'otaPubkey', (v: string) => {
          this.otaPubkey = v;
        })
        this.note2(mt('mobile.me.otaPubkeyHint'))

        Row() {
          this.btn2(mt('mobile.me.otaSave'), AppTheme.c('accent-strong'), (): void => {
            this.otaSave();
          })
          Button(this.checking ? mt('mobile.me.checking') : mt('mobile.me.checkUpdate'))
            .constraintSize({ minWidth: 120 })
            .height(44)
            .fontSize(13)
            .margin({ left: 12 })
            .enabled(!this.checking)
            .backgroundColor('#1E3A8A')
            .onClick(() => {
              this.checkUpdate();
            })
          Blank()
        }
        .width('100%')
        .margin({ top: 8 })

        this.note2(mt('mobile.me.otaNoteAbout'))
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }

  /** 新版本对话框：版本 / 说明 / 大小 + 下载（进度内联展示） */
  @Builder
  otaUpdateDialog() {
    Column() {
      Blank()
      Column() {
        Text(tf('mobile.me.otaNewVersion', [this.otaVersion])).fontSize(15).fontColor(AppTheme.c('text-primary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).fontWeight(FontWeight.Bold)
          .width('100%')
          .padding({ left: 18, right: 18, top: 16, bottom: 4 })
        Row() {
          Text(`${mt('mobile.me.otaSizeLabel')}: ${this.fmtSize(this.otaSize)}`).fontSize(12).fontColor(AppTheme.c('text-secondary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.otaReleaseDate).fontSize(12).fontColor(AppTheme.c('text-muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ left: 18, right: 18, bottom: 4 })

        this.fieldLabel2(mt('mobile.me.otaNotesLabel'))
        Scroll() {
          Column() {
            Text(this.otaNotes.length > 0 ? this.otaNotes : '—').fontSize(12).fontColor(AppTheme.c('text-primary')).maxLines(8).textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: 160 })
        .padding({ left: 18, right: 18 })

        if (this.otaBusy) {
          Text(tf('mobile.me.otaDownloading', [`${this.otaPct}`])).fontSize(12).fontColor(AppTheme.c('accent-text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .padding({ left: 18, right: 18, top: 8 })
        }

        Row() {
          Button(mt('mobile.me.otaLater'))
            .constraintSize({ minWidth: 96 })
            .height(44)
            .backgroundColor(AppTheme.c('bg-secondary'))
            .fontColor(AppTheme.c('text-secondary'))
            .enabled(!this.otaBusy)
            .onClick(() => {
              this.otaDialogOpen = false;
            })
          Button(this.otaBusy ? `${this.otaPct}%` : mt('mobile.me.otaDownload'))
            .constraintSize({ minWidth: 120 })
            .height(44)
            .margin({ left: 12 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .fontColor(AppTheme.c('bg-primary'))
            .enabled(!this.otaBusy)
            .onClick(() => {
              this.otaDownload();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ left: 18, right: 18, top: 12, bottom: 14 })
      }
      .width('86%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(14)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
    .onClick(() => {
      if (!this.otaBusy) {
        this.otaDialogOpen = false;
      }
    })
  }

  /** 安装指引对话框：HAP 本地路径 + hdc install 命令（可复制）+ 市场更新说明 */
  @Builder
  otaGuideDialog() {
    Column() {
      Blank()
      Column() {
        EText({
          content: mt('mobile.me.otaInstallGuide'), fsize: 15, weight: FontWeight.Bold,
          color: AppTheme.c('text-primary'), lines: 1
        })
          .width('100%')
          .padding({ left: 18, right: 18, top: 16, bottom: 4 })
        Text(this.otaPath).fontSize(11).fontColor(AppTheme.c('text-secondary')).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ left: 18, right: 18, top: 4 })
        Text(this.otaCmd).fontSize(12).fontColor(AppTheme.c('accent-text')).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding(10)
          .margin({ left: 18, right: 18, top: 8 })
          .borderRadius(8)
          .backgroundColor(AppTheme.c('bg-primary'))
        this.note2(mt('mobile.me.otaGuideTip'))

        Row() {
          Button(mt('mobile.me.otaCopy'))
            .constraintSize({ minWidth: 120 })
            .height(44)
            .backgroundColor('#1E3A8A')
            .onClick(() => {
              this.otaCopyCmd();
            })
          Button(mt('mobile.me.ok'))
            .constraintSize({ minWidth: 96 })
            .height(44)
            .margin({ left: 12 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .fontColor(AppTheme.c('bg-primary'))
            .onClick(() => {
              this.otaGuideOpen = false;
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ left: 18, right: 18, top: 12, bottom: 14 })
      }
      .width('86%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(14)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
    .onClick(() => {
      this.otaGuideOpen = false;
    })
  }

  /* ---------- 升级 / 反馈 / 关于 ---------- */

  @Builder
  aboutPanel() {
    Scroll() {
      Column() {
        Row() {
          EText({ content: mt('mobile.me.version'), fsize: 14, color: AppTheme.c('text-primary'), lines: 1 })
            .layoutWeight(1)
          Text(this.versionText.length > 0 ? this.versionText : '—').fontSize(13).fontColor(AppTheme.c('text-secondary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 8 })
        }
        .width('100%')
        .constraintSize({ minHeight: 56 })
        .padding({ left: 12, right: 12 })
        .margin({ top: 4 })
        .borderRadius(12)
        .backgroundColor(AppTheme.c('bg-elevated'))
        Button(this.checking ? mt('mobile.me.checking') : mt('mobile.me.checkUpdate'))
          .constraintSize({ minWidth: 160 })
          .height(44)
          .width('100%')
          .margin({ top: 8 })
          .enabled(!this.checking)
          .backgroundColor('#1E3A8A')
          .onClick(() => {
            this.checkUpdate();
          })
        this.note2(mt('mobile.me.otaNoteAbout'))

        Row() {
          this.btn2(mt('mobile.me.feedback'), '#334155', (): void => {
            // TODO(NAPI-GAP feedback)：系统相册选图 + 上传/邮件提交通道。
            this.showToast(mt('mobile.me.fbTodo'));
          })
        }
        .width('100%')
        .margin({ top: 8 })

        EText({ content: mt('mobile.me.aboutSub'), fsize: 12, color: AppTheme.c('text-muted'), lines: 2 })
          .width('100%')
          .margin({ top: 16 })
        EText({ content: 'EasySSH · russh / russh-sftp / fwknop(fko) · ArkTS + xterm.js', fsize: 11,
          color: AppTheme.c('text-secondary'), lines: 2 })
          .width('100%')
          .margin({ top: 4 })
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
  }
}
