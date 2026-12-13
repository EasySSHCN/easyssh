/* EasySSH 手机版 · 工具聚合页（工具 Tab，§6.5）。
 *
 * 形态：六卡片宫格 + 页内子面板（panel 状态机切换，子面板全部内联本文件）：
 *   1 端口转发  列表每条启停开关；会话范围；数据存 preferences（隧道执行 TODO 桩）
 *   2 SPA 敲门  一键敲门卡片 + 绑定会话说明（E7：绑定后作会话"连接前动作"）
 *   3 宏序列    列表 + 步骤编辑器（发送/等待/确认三型，步骤增删/上移下移）
 *   4 快捷命令  增删排序 + 会话范围（'*'=全部会话）
 *   5 批量广播  会话多选（候选标签 + 多选持久化；活跃会话源集成期接会话中枢）
 *   6 延迟监控  主机列表批量探测（复用 NAPI sshProbe：SSH banner 探测计时≈RTT）
 *
 * 数据面：preferences 文件 mobile_tools（键 tools.*，JSON 数组/对象序列化）。
 * NAPI 缺口 TODO：本地端口监听转发（forward tunnel）、fwknop 敲门（fko）、
 *   广播执行入口（终端页顶栏 📥 接线）、批量探测异步化（sshProbe 为同步阻塞实现）。
 */

import bridgeMod from 'libeasyssh_napi.so';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { t, tf } from '../common/i18n';
import { getSecure, setSecure } from '../common/securestore';
import { EText } from '../common/EText';
import { AppTheme } from '../common/Theme';

const TAG: string = 'easyssh-tools';
const PREF_TOOLS: string = 'mobile_tools';

/* ---------- 本页词条（集成收口：词典已并入 common/i18n.ets mobile 段，走全局 t() 回落链） ---------- */

function mt(key: string): string {
  return t(key);
}

/* ---------- 数据模型 ---------- */

interface ForwardRule {
  id: string;
  name: string;
  scope: string;       // ''=全部会话；否则会话标签
  localPort: number;
  targetHost: string;
  targetPort: number;
  running: boolean;
}

interface KnockProfile {
  host: string;
  sshPort: number;
  ports: string;       // 逗号分隔端口序列
  delayMs: number;
  bindSession: string;
}

interface MacroStep {
  type: string;        // 'send' | 'wait' | 'confirm'
  arg: string;
}

interface Macro {
  id: string;
  name: string;
  steps: MacroStep[];
}

interface QuickCmd {
  id: string;
  cmd: string;
  scope: string;       // ''=全部会话
}

interface PingHost {
  id: string;
  host: string;
  port: number;
  lastMs: number;
  ok: boolean;
  measured: boolean;
  measuring: boolean;
}

function newId(prefix: string): string {
  return `${prefix}${Date.now()}${Math.floor(Math.random() * 900 + 100)}`;
}

@Component
export struct ToolsPage {
  @State panel: string = '';          // ''=宫格 | forward|knock|macro|quick|broadcast|ping
  @State toast: string = '';
  // 数据
  @State forwards: ForwardRule[] = [];
  @State knock: KnockProfile = { host: '', sshPort: 22, ports: '', delayMs: 100, bindSession: '' };
  @State macros: Macro[] = [];
  @State macroEditId: string = '';    // ''=宏列表态；否则编辑器
  @State quick: QuickCmd[] = [];
  @State bcCandidates: string[] = [];
  @State bcSelected: string[] = [];
  @State pings: PingHost[] = [];
  // 表单
  @State fwdName: string = '';
  @State fwdScope: string = '';
  @State fwdLocalPort: string = '';
  @State fwdHost: string = '';
  @State fwdTargetPort: string = '';
  @State knHost: string = '';
  @State knSshPort: string = '22';
  @State knPorts: string = '';
  @State knDelay: string = '100';
  @State knBind: string = '';
  @State macName: string = '';
  @State stepType: string = 'send';
  @State stepArg: string = '';
  @State qkCmd: string = '';
  @State qkScope: string = '';
  @State bcInput: string = '';
  @State pgHost: string = '';
  @State pgPort: string = '22';
  // it-s2 敲门接线：SPA Key（securestore me.spa.key，与 Me 页 SPA 默认参数同源）+ 窗口倒计时
  @State knSpaKey: string = '';
  @State knockCountdown: number = 0;
  @State knockFiring: boolean = false;
  private knockTimer: number = -1;

  aboutToAppear(): void {
    this.loadAll();
  }

  /* ---------- preferences 读写 ---------- */

  private prefRaw(key: string, def: string): string {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = preferences.getPreferencesSync(ctx, { name: PREF_TOOLS });
      const v = p.getSync(key, def);
      return `${v}`;
    } catch (e) {
      hilog.warn(0, TAG, 'prefRaw %{public}s fail: %{public}s', key, (e as Error).message);
      return def;
    }
  }

  private prefPut(key: string, value: string): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const p = preferences.getPreferencesSync(ctx, { name: PREF_TOOLS });
      p.putSync(key, value);
      p.flush();
    } catch (e) {
      hilog.warn(0, TAG, 'prefPut %{public}s fail: %{public}s', key, (e as Error).message);
    }
  }

  private loadAll(): void {
    try {
      const f = JSON.parse(this.prefRaw('tools.forwards', '[]')) as ForwardRule[];
      this.forwards = Array.isArray(f) ? f : [];
    } catch (e) {
      this.forwards = [];
    }
    try {
      const k = JSON.parse(this.prefRaw('tools.knock',
        '{"host":"","sshPort":22,"ports":"","delayMs":100,"bindSession":""}')) as KnockProfile;
      this.knock = k;
    } catch (e) {
      this.knock = { host: '', sshPort: 22, ports: '', delayMs: 100, bindSession: '' };
    }
    try {
      const m = JSON.parse(this.prefRaw('tools.macros', '[]')) as Macro[];
      this.macros = Array.isArray(m) ? m : [];
    } catch (e) {
      this.macros = [];
    }
    try {
      const q = JSON.parse(this.prefRaw('tools.quick', '[]')) as QuickCmd[];
      this.quick = Array.isArray(q) ? q : [];
    } catch (e) {
      this.quick = [];
    }
    try {
      const b = JSON.parse(this.prefRaw('tools.bcCandidates', '[]')) as string[];
      this.bcCandidates = Array.isArray(b) ? b : [];
    } catch (e) {
      this.bcCandidates = [];
    }
    try {
      const s = JSON.parse(this.prefRaw('tools.bcSelected', '[]')) as string[];
      this.bcSelected = Array.isArray(s) ? s : [];
    } catch (e) {
      this.bcSelected = [];
    }
    try {
      const p = JSON.parse(this.prefRaw('tools.ping', '[]')) as PingHost[];
      this.pings = Array.isArray(p) ? p : [];
    } catch (e) {
      this.pings = [];
    }
    this.knHost = this.knock.host;
    this.knSshPort = `${this.knock.sshPort}`;
    this.knPorts = this.knock.ports;
    this.knDelay = `${this.knock.delayMs}`;
    this.knBind = this.knock.bindSession;
    // it-s2：SPA Key 与 Me 页同源（securestore me.spa.key；SPA 模式 knockFire 必填）
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      this.knSpaKey = getSecure(ctx, 'me.spa.key');
    } catch (e) {
      this.knSpaKey = '';
    }
  }

  /** it-s2 敲门接线：knockFire(cfgJson)——序列模式 {host,sshPort,ports,delayMs}；
   *  SPA 模式（Me 页"加密敲门"开启）追加 {type:'spa',key,hmacKey}（hmacKey 暂用同 key，
   *  简化语义）。成功返回 {windowSec,...} 驱动按钮倒计时，窗口期内禁止重发。 */
  private async fireKnock(): Promise<void> {
    if (this.knockFiring) {
      return;
    }
    if (this.knHost.trim().length === 0 || this.knPorts.trim().length === 0) {
      this.showToast(mt('mobile.tools.toastInvalid'));
      return;
    }
    if (this.knockCountdown > 0) {
      return; // 开放窗口进行中
    }
    this.saveKnock();
    const cfg: Record<string, Object> = {
      'host': this.knHost.trim(),
      'sshPort': this.parseIntOr(this.knSshPort, 22),
      'ports': this.knPorts.trim(),
      'delayMs': this.parseIntOr(this.knDelay, 100)
    };
    let spaOn = false;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const meP = preferences.getPreferencesSync(ctx, { name: 'mobile_me' });
      spaOn = meP.getSync('me.spa.encrypt', false) as boolean;
      if (spaOn) {
        const key = getSecure(ctx, 'me.spa.key');
        if (key.length === 0) {
          this.showToast(mt('mobile.tools.knockSpaKey'));
          return;
        }
        cfg['type'] = 'spa';
        cfg['key'] = key;
        cfg['hmacKey'] = key; // 简化语义：HMAC 密钥与加密密钥同源
      }
    } catch (e) {
      hilog.warn(0, TAG, 'knock spa cfg fail: %{public}s', (e as Error).message);
    }
    this.knockFiring = true;
    try {
      const r: string = await bridgeMod.knockFire(JSON.stringify(cfg));
      const v: Record<string, Object> = JSON.parse(r) as Record<string, Object>;
      const windowSec = Number(v['windowSec']) > 0 ? Number(v['windowSec']) : 30;
      const elapsedMs = Number(v['elapsedMs']);
      this.showToast(tf('mobile.tools.knockOk', [String(windowSec), String(elapsedMs)]));
      this.startKnockCountdown(windowSec);
    } catch (e) {
      this.showToast(`${(e as Error).message}`);
    } finally {
      this.knockFiring = false;
    }
  }

  private startKnockCountdown(sec: number): void {
    this.knockCountdown = sec;
    if (this.knockTimer >= 0) {
      clearInterval(this.knockTimer);
    }
    this.knockTimer = setInterval(() => {
      this.knockCountdown -= 1;
      if (this.knockCountdown <= 0) {
        clearInterval(this.knockTimer);
        this.knockTimer = -1;
        this.knockCountdown = 0;
      }
    }, 1000);
  }

  aboutToDisappear(): void {
    if (this.knockTimer >= 0) {
      clearInterval(this.knockTimer);
      this.knockTimer = -1;
    }
  }

  private saveForwards(): void {
    this.prefPut('tools.forwards', JSON.stringify(this.forwards));
  }

  private saveKnock(): void {
    const k: KnockProfile = {
      host: this.knHost.trim(), sshPort: this.parseIntOr(this.knSshPort, 22),
      ports: this.knPorts.trim(), delayMs: this.parseIntOr(this.knDelay, 100),
      bindSession: this.knBind.trim(),
    };
    this.knock = k;
    this.prefPut('tools.knock', JSON.stringify(k));
  }

  private saveMacros(): void {
    this.prefPut('tools.macros', JSON.stringify(this.macros));
  }

  private saveQuick(): void {
    this.prefPut('tools.quick', JSON.stringify(this.quick));
  }

  private saveBroadcast(): void {
    this.prefPut('tools.bcCandidates', JSON.stringify(this.bcCandidates));
    this.prefPut('tools.bcSelected', JSON.stringify(this.bcSelected));
  }

  private savePing(): void {
    this.prefPut('tools.ping', JSON.stringify(this.pings));
  }

  private parseIntOr(s: string, def: number): number {
    const v = Number.parseInt(s.trim());
    return Number.isNaN(v) ? def : v;
  }

  private showToast(msg: string): void {
    this.toast = msg;
    setTimeout(() => {
      if (this.toast === msg) {
        this.toast = '';
      }
    }, 2000);
  }

  /* ---------- 延迟测量（sshProbe 计时；同步阻塞逐台测，批量异步 TODO） ---------- */

  private async measureOne(target: PingHost): Promise<void> {
    const idx = this.pings.findIndex((p: PingHost) => p.id === target.id);
    if (idx < 0) {
      return;
    }
    this.pings[idx].measuring = true;
    this.pings = this.pings.slice();
    let ok = false;
    const t0 = Date.now();
    try {
      const r: string = await bridgeMod.sshProbe(target.host, target.port);
      ok = r.startsWith('OK|');
    } catch (e) {
      ok = false;
    }
    const ms = Date.now() - t0;
    const i2 = this.pings.findIndex((p: PingHost) => p.id === target.id);
    if (i2 >= 0) {
      this.pings[i2].measuring = false;
      this.pings[i2].measured = true;
      this.pings[i2].ok = ok;
      this.pings[i2].lastMs = ms;
    }
    this.pings = this.pings.slice();
    this.savePing();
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
                this.macroEditId = '';
                this.panel = '';
              })
          }
          Text(this.panel === '' ? mt('mobile.tools.title') : this.panelTitle(this.panel)).fontSize(18).fontColor(AppTheme.c('text-primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontWeight(FontWeight.Bold)
            .layoutWeight(1)
            .margin({ left: this.panel === '' ? 0 : 10 })
        }
        .width('100%')
        .height(52)
        .padding({ left: 16, right: 16 })

        if (this.panel === '') {
          this.gridPanel()
        } else if (this.panel === 'forward') {
          this.forwardPanel()
        } else if (this.panel === 'knock') {
          this.knockPanel()
        } else if (this.panel === 'macro') {
          this.macroPanel()
        } else if (this.panel === 'quick') {
          this.quickPanel()
        } else if (this.panel === 'broadcast') {
          this.broadcastPanel()
        } else if (this.panel === 'ping') {
          this.pingPanel()
        }
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)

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
    if (p === 'forward') {
      return mt('mobile.tools.gridForward');
    }
    if (p === 'knock') {
      return mt('mobile.tools.gridKnock');
    }
    if (p === 'macro') {
      return mt('mobile.tools.gridMacro');
    }
    if (p === 'quick') {
      return mt('mobile.tools.gridQuick');
    }
    if (p === 'broadcast') {
      return mt('mobile.tools.gridBroadcast');
    }
    return mt('mobile.tools.gridPing');
  }

  /* ---------- 宫格 ---------- */

  @Builder
  gridPanel() {
    Grid() {
      ForEach(['forward', 'knock', 'macro', 'quick', 'broadcast', 'ping'], (p: string) => {
        GridItem() {
          Column() {
            Text(this.gridGlyph(p)).fontSize(26).fontColor(AppTheme.c('accent-text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.panelTitle(p)).fontSize(14).fontColor(AppTheme.c('text-primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontWeight(FontWeight.Medium)
              .margin({ top: 8 })
            Text(this.gridSub(p)).fontSize(11).fontColor(AppTheme.c('text-secondary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 4 })
          }
          .width('100%')
          .height(108)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(AppTheme.c('bg-elevated'))
          .borderRadius(12)
          .onClick(() => {
            this.panel = p;
          })
        }
        .padding(6)
      }, (p: string) => p)
    }
    .columnsTemplate('1fr 1fr')
    .rowsGap(6)
    .columnsGap(6)
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 12, right: 12, bottom: 12 })
  }

  private gridGlyph(p: string): string {
    if (p === 'forward') {
      return '⇄';
    }
    if (p === 'knock') {
      return '🚪';
    }
    if (p === 'macro') {
      return '📝';
    }
    if (p === 'quick') {
      return '⚡';
    }
    if (p === 'broadcast') {
      return '📢';
    }
    return '📡';
  }

  private gridSub(p: string): string {
    if (p === 'forward') {
      return mt('mobile.tools.gridForwardSub');
    }
    if (p === 'knock') {
      return mt('mobile.tools.gridKnockSub');
    }
    if (p === 'macro') {
      return mt('mobile.tools.gridMacroSub');
    }
    if (p === 'quick') {
      return mt('mobile.tools.gridQuickSub');
    }
    if (p === 'broadcast') {
      return mt('mobile.tools.gridBroadcastSub');
    }
    return mt('mobile.tools.gridPingSub');
  }

  /* ---------- 通用小组件 ---------- */

  @Builder
  fieldLabel(label: string) {
    EText({ content: label, fsize: 12, color: AppTheme.c('text-secondary'), lines: 2 })
      .width('100%')
      .margin({ top: 10, bottom: 4 })
  }

  /**
   * B（v5.3.9）：输入框受控值唯一读取点。形参只有字段键（常量），Builder 内按键直接读
   * 对应 @State，避免 TextInput 的 text 变成按值快照（清空/回填时不刷新）。
   */
  private inputValue(field: string): string {
    if (field === 'fwdName') {
      return this.fwdName;
    }
    if (field === 'fwdLocalPort') {
      return this.fwdLocalPort;
    }
    if (field === 'fwdHost') {
      return this.fwdHost;
    }
    if (field === 'fwdTargetPort') {
      return this.fwdTargetPort;
    }
    if (field === 'fwdScope') {
      return this.fwdScope;
    }
    if (field === 'knHost') {
      return this.knHost;
    }
    if (field === 'knSshPort') {
      return this.knSshPort;
    }
    if (field === 'knPorts') {
      return this.knPorts;
    }
    if (field === 'knDelay') {
      return this.knDelay;
    }
    if (field === 'knSpaKey') {
      return this.knSpaKey;
    }
    if (field === 'knBind') {
      return this.knBind;
    }
    if (field === 'macName') {
      return this.macName;
    }
    if (field === 'stepArg') {
      return this.stepArg;
    }
    if (field === 'qkCmd') {
      return this.qkCmd;
    }
    if (field === 'qkScope') {
      return this.qkScope;
    }
    return this.bcInput;
  }

  /** B：textInput(placeholder, field, onChange) —— 形参只剩常量占位/字段键与回调。 */
  @Builder
  textInput(placeholder: string, field: string, onChange: (v: string) => void) {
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
  noteBar(text: string) {
    Row() {
      EText({ content: text, fsize: 11, color: AppTheme.c('warning'), lines: 2 })
    }
    .width('100%')
    .padding(10)
    .borderRadius(8)
    .backgroundColor('#78350F')
    .margin({ top: 8 })
  }

  @Builder
  miniBtn(label: string, bg: string, onTap: () => void) {
    Button(label)
      .constraintSize({ minWidth: 56 })
      .height(40)
      .fontSize(12)
      .backgroundColor(bg)
      .onClick(() => {
        onTap();
      })
  }

  /* ---------- 端口转发 ---------- */

  @Builder
  forwardPanel() {
    Column() {
      Scroll() {
        Column() {
          this.fieldLabel(mt('mobile.tools.fwdName'))
          this.textInput(mt('mobile.tools.fwdName'), 'fwdName', (v: string) => {
            this.fwdName = v;
          })
          this.fieldLabel(mt('mobile.tools.fwdLocalPort'))
          this.textInput('8080', 'fwdLocalPort', (v: string) => {
            this.fwdLocalPort = v;
          })
          this.fieldLabel(mt('mobile.tools.fwdHost'))
          this.textInput('127.0.0.1', 'fwdHost', (v: string) => {
            this.fwdHost = v;
          })
          this.fieldLabel(mt('mobile.tools.fwdTargetPort'))
          this.textInput('3306', 'fwdTargetPort', (v: string) => {
            this.fwdTargetPort = v;
          })
          this.fieldLabel(mt('mobile.tools.fwdScope'))
          this.textInput(mt('mobile.tools.fwdScope'), 'fwdScope', (v: string) => {
            this.fwdScope = v;
          })
          Button(mt('mobile.tools.add'))
            .constraintSize({ minWidth: 120 })
            .height(44)
            .width('100%')
            .margin({ top: 12 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .onClick(() => {
              const lp = this.parseIntOr(this.fwdLocalPort, 0);
              const tp = this.parseIntOr(this.fwdTargetPort, 0);
              if (this.fwdName.trim().length === 0 || lp <= 0 || this.fwdHost.trim().length === 0 || tp <= 0) {
                this.showToast(mt('mobile.tools.toastInvalid'));
                return;
              }
              const r: ForwardRule = {
                id: newId('fwd'), name: this.fwdName.trim(), scope: this.fwdScope.trim(),
                localPort: lp, targetHost: this.fwdHost.trim(), targetPort: tp, running: false,
              };
              this.forwards = this.forwards.concat([r]);
              this.saveForwards();
              this.fwdName = '';
              this.fwdLocalPort = '';
              this.fwdHost = '';
              this.fwdTargetPort = '';
              this.fwdScope = '';
              this.showToast(mt('mobile.tools.saved'));
            })
          this.noteBar(mt('mobile.tools.fwdTodo'))

          EText({ content: mt('mobile.tools.listTitle'), fsize: 13, weight: FontWeight.Medium, color: AppTheme.c('text-primary'), lines: 1 })
            .width('100%')
            .margin({ top: 16, bottom: 4 })
          if (this.forwards.length === 0) {
            EText({ content: mt('mobile.tools.empty'), fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
              .width('100%')
          } else {
            ForEach(this.forwards, (r: ForwardRule, idx: number) => {
              Column() {
                Row() {
                  Column() {
                    EText({ content: r.name, fsize: 14, weight: FontWeight.Medium, color: AppTheme.c('text-primary'), lines: 1 })
                    EText({ content: `:${r.localPort} → ${r.targetHost}:${r.targetPort}${r.scope.length > 0 ? ` · ${r.scope}` : ''}`,
                      fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
                      .margin({ top: 2 })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: r.running })
                    .selectedColor(AppTheme.c('accent-strong'))
                    .onChange((on: boolean) => {
                      // TODO(NAPI-GAP forward-tunnel)：开启时经 NAPI 建本地监听隧道（本页仅持久化开关态）
                      this.forwards[idx].running = on;
                      this.forwards = this.forwards.slice();
                      this.saveForwards();
                    })
                  Button(mt('mobile.tools.del'))
                    .constraintSize({ minWidth: 56 })
                    .height(40)
                    .fontSize(12)
                    .backgroundColor('#7F1D1D')
                    .margin({ left: 8 })
                    .onClick(() => {
                      this.forwards.splice(idx, 1);
                      this.forwards = this.forwards.slice();
                      this.saveForwards();
                      this.showToast(mt('mobile.tools.deleted'));
                    })
                }
                .width('100%')
              }
              .width('100%')
              .padding(12)
              .margin({ top: 6 })
              .borderRadius(12)
              .backgroundColor(AppTheme.c('bg-elevated'))
            }, (r: ForwardRule) => `${r.id}:${r.running}`)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 20 })
      }
      .layoutWeight(1)
      .scrollable(ScrollDirection.Vertical)
    }
    .width('100%')
    .layoutWeight(1)
  }

  /* ---------- SPA 敲门 ---------- */

  @Builder
  knockPanel() {
    Column() {
      Scroll() {
        Column() {
          this.fieldLabel(mt('mobile.tools.knockHost'))
          this.textInput('gw.example.com', 'knHost', (v: string) => {
            this.knHost = v;
          })
          this.fieldLabel(mt('mobile.tools.knockSshPort'))
          this.textInput('22', 'knSshPort', (v: string) => {
            this.knSshPort = v;
          })
          this.fieldLabel(mt('mobile.tools.knockPorts'))
          this.textInput('60000,60001,60002', 'knPorts', (v: string) => {
            this.knPorts = v;
          })
          this.fieldLabel(mt('mobile.tools.knockDelay'))
          this.textInput('100', 'knDelay', (v: string) => {
            this.knDelay = v;
          })
          this.fieldLabel(mt('mobile.tools.knockSpaKey'))
          this.textInput(mt('mobile.tools.knockSpaKey'), 'knSpaKey', (v: string) => {
            this.knSpaKey = v;
            try {
              const ctx = getContext(this) as common.UIAbilityContext;
              setSecure(ctx, 'me.spa.key', v.trim());
            } catch (e) {
            }
          })
          this.fieldLabel(mt('mobile.tools.knockBind'))
          this.textInput(mt('mobile.tools.knockBind'), 'knBind', (v: string) => {
            this.knBind = v;
          })
          Row() {
            EText({ content: mt('mobile.tools.knockBindHint'), fsize: 11, color: AppTheme.c('accent-text'), lines: 3 })
              .layoutWeight(1)
          }
          .width('100%')
          .padding(10)
          .borderRadius(8)
          .backgroundColor('#064E3B')
          .margin({ top: 8 })

          Row() {
            Button(mt('mobile.tools.save'))
              .constraintSize({ minWidth: 110 })
              .height(44)
              .layoutWeight(1)
              .backgroundColor('#334155')
              .onClick(() => {
                if (this.knHost.trim().length === 0 || this.knPorts.trim().length === 0) {
                  this.showToast(mt('mobile.tools.toastInvalid'));
                  return;
                }
                this.saveKnock();
                this.showToast(mt('mobile.tools.saved'));
              })
            Button(this.knockFiring ? mt('mobile.tools.knockFire') + '…'
              : (this.knockCountdown > 0 ? `${mt('mobile.tools.knockFire')} ${this.knockCountdown}s` : mt('mobile.tools.knockFire')))
              .constraintSize({ minWidth: 110 })
              .height(44)
              .layoutWeight(1)
              .margin({ left: 10 })
              .backgroundColor(this.knockCountdown > 0 ? '#065F46' : AppTheme.c('accent-strong'))
              .onClick(() => {
                // it-s2：knockFire 真实接线（序列/SPA 双模；成功 windowSec 倒计时防重发）
                this.fireKnock();
              })
          }
          .width('100%')
          .margin({ top: 12 })
          this.noteBar(mt('mobile.tools.knockBindHint'))
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 20 })
      }
      .layoutWeight(1)
      .scrollable(ScrollDirection.Vertical)
    }
    .width('100%')
    .layoutWeight(1)
  }

  /* ---------- 宏序列 ---------- */

  @Builder
  macroPanel() {
    Column() {
      if (this.macroEditId === '') {
        // 宏列表
        Column() {
          this.fieldLabel(mt('mobile.tools.macroName'))
          this.textInput(mt('mobile.tools.macroName'), 'macName', (v: string) => {
            this.macName = v;
          })
          Button(mt('mobile.tools.add'))
            .constraintSize({ minWidth: 120 })
            .height(44)
            .width('100%')
            .margin({ top: 10 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .onClick(() => {
              if (this.macName.trim().length === 0) {
                this.showToast(mt('mobile.tools.toastInvalid'));
                return;
              }
              const m: Macro = { id: newId('mac'), name: this.macName.trim(), steps: [] };
              this.macros = this.macros.concat([m]);
              this.saveMacros();
              this.macName = '';
              this.showToast(mt('mobile.tools.saved'));
            })
          this.noteBar(mt('mobile.tools.macroTodo'))
          if (this.macros.length === 0) {
            EText({ content: mt('mobile.tools.empty'), fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
              .width('100%')
              .margin({ top: 14 })
          } else {
            ForEach(this.macros, (m: Macro, idx: number) => {
              Row() {
                Column() {
                  EText({ content: m.name, fsize: 14, weight: FontWeight.Medium, color: AppTheme.c('text-primary'), lines: 1 })
                  EText({ content: `${mt('mobile.tools.macroSteps')} ${m.steps.length}`,
                    fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .onClick(() => {
                  this.macroEditId = m.id;
                })
                this.miniBtn(mt('mobile.tools.del'), '#7F1D1D', (): void => {
                  this.macros.splice(idx, 1);
                  this.macros = this.macros.slice();
                  this.saveMacros();
                })
              }
              .width('100%')
              .height(64)
              .padding({ left: 12, right: 8 })
              .margin({ top: 6 })
              .borderRadius(12)
              .backgroundColor(AppTheme.c('bg-elevated'))
            }, (m: Macro) => `${m.id}:${m.steps.length}`)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 20 })
      } else {
        // 步骤编辑器
        this.macroEditor()
      }
    }
    .width('100%')
    .layoutWeight(1)
  }

  private macroById(): Macro | null {
    for (let i = 0; i < this.macros.length; i++) {
      if (this.macros[i].id === this.macroEditId) {
        return this.macros[i];
      }
    }
    return null;
  }

  @Builder
  macroEditor() {
    Column() {
      Scroll() {
        Column() {
          Text(this.macroById() === null ? '' : this.macroById()!.name).fontSize(15).fontColor(AppTheme.c('text-primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontWeight(FontWeight.Bold)
            .width('100%')
          this.stepTypePicker()
          this.fieldLabel(mt('mobile.tools.stepArgPh'))
          this.textInput(mt('mobile.tools.stepArgPh'), 'stepArg', (v: string) => {
            this.stepArg = v;
          })
          Button(mt('mobile.tools.addStep'))
            .constraintSize({ minWidth: 120 })
            .height(44)
            .width('100%')
            .margin({ top: 10 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .onClick(() => {
              const m = this.macroById();
              if (m === null) {
                return;
              }
              const idx = this.macros.findIndex((x: Macro) => x.id === m.id);
              const st: MacroStep = { type: this.stepType, arg: this.stepArg.trim() };
              this.macros[idx].steps = this.macros[idx].steps.concat([st]);
              this.macros = this.macros.slice();
              this.saveMacros();
              this.stepArg = '';
            })
          EText({ content: mt('mobile.tools.macroSteps'), fsize: 13, weight: FontWeight.Medium, color: AppTheme.c('text-primary'), lines: 1 })
            .width('100%')
            .margin({ top: 14, bottom: 4 })
          if (this.macroById() !== null && this.macroById()!.steps.length === 0) {
            EText({ content: mt('mobile.tools.empty'), fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
              .width('100%')
          }
          if (this.macroById() !== null) {
            ForEach(this.macroById()!.steps, (s: MacroStep, si: number) => {
              Row() {
                EText({ content: `${si + 1}`, fsize: 12, color: AppTheme.c('text-muted'), lines: 1 }).width(20)
                Text(this.stepTypeLabel(s.type)).fontSize(12).fontColor(s.type === 'confirm' ? AppTheme.c('warning') : AppTheme.c('accent-text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width(64)
                EText({ content: s.arg.length === 0 ? '—' : s.arg, fsize: 13, color: AppTheme.c('text-primary'), lines: 1 })
                  .layoutWeight(1)
                  .margin({ left: 8 })
                this.miniBtn('↑', '#334155', (): void => {
                  this.moveStep(si, -1);
                })
                this.miniBtn('↓', '#334155', (): void => {
                  this.moveStep(si, 1);
                })
                this.miniBtn(mt('mobile.tools.del'), '#7F1D1D', (): void => {
                  const m = this.macroById();
                  if (m === null) {
                    return;
                  }
                  const idx = this.macros.findIndex((x: Macro) => x.id === m.id);
                  this.macros[idx].steps.splice(si, 1);
                  this.macros = this.macros.slice();
                  this.saveMacros();
                })
              }
              .width('100%')
              .height(52)
              .padding({ left: 8, right: 4 })
              .margin({ top: 4 })
              .borderRadius(10)
              .backgroundColor(AppTheme.c('bg-elevated'))
            }, (s: MacroStep, si: number) => `${si}:${s.type}:${s.arg}`)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 20 })
      }
      .layoutWeight(1)
      .scrollable(ScrollDirection.Vertical)
    }
    .width('100%')
    .layoutWeight(1)
  }

  private stepTypeLabel(t: string): string {
    if (t === 'wait') {
      return mt('mobile.tools.stepWait');
    }
    if (t === 'confirm') {
      return mt('mobile.tools.stepConfirm');
    }
    return mt('mobile.tools.stepSend');
  }

  private moveStep(idx: number, delta: number): void {
    const m = this.macroById();
    if (m === null) {
      return;
    }
    const mi = this.macros.findIndex((x: Macro) => x.id === m.id);
    const steps = this.macros[mi].steps;
    const ni = idx + delta;
    if (ni < 0 || ni >= steps.length) {
      return;
    }
    const tmp = steps[idx];
    steps[idx] = steps[ni];
    steps[ni] = tmp;
    this.macros[mi].steps = steps.slice();
    this.macros = this.macros.slice();
    this.saveMacros();
  }

  /** 三型步骤选择器（发送/等待/确认） */
  @Builder
  stepTypePicker() {
    Row() {
      this.typeChip(mt('mobile.tools.stepSend'), 'send')
      this.typeChip(mt('mobile.tools.stepWait'), 'wait')
      this.typeChip(mt('mobile.tools.stepConfirm'), 'confirm')
    }
    .width('100%')
    .margin({ top: 10 })
  }

  @Builder
  typeChip(label: string, val: string) {
    Button(label)
      .constraintSize({ minWidth: 88 })
      .height(40)
      .fontSize(13)
      .layoutWeight(1)
      .backgroundColor(this.stepType === val ? AppTheme.c('accent-strong') : '#334155')
      .margin({ right: 6 })
      .onClick(() => {
        this.stepType = val;
      })
  }

  /* ---------- 快捷命令 ---------- */

  @Builder
  quickPanel() {
    Column() {
      Scroll() {
        Column() {
          this.fieldLabel(mt('mobile.tools.quickCmd'))
          this.textInput('systemctl status nginx', 'qkCmd', (v: string) => {
            this.qkCmd = v;
          })
          this.fieldLabel(mt('mobile.tools.quickScope'))
          this.textInput(mt('mobile.tools.quickScope'), 'qkScope', (v: string) => {
            this.qkScope = v;
          })
          Button(mt('mobile.tools.add'))
            .constraintSize({ minWidth: 120 })
            .height(44)
            .width('100%')
            .margin({ top: 10 })
            .backgroundColor(AppTheme.c('accent-strong'))
            .onClick(() => {
              if (this.qkCmd.trim().length === 0) {
                this.showToast(mt('mobile.tools.toastInvalid'));
                return;
              }
              const q: QuickCmd = { id: newId('qk'), cmd: this.qkCmd.trim(), scope: this.qkScope.trim() };
              this.quick = this.quick.concat([q]);
              this.saveQuick();
              this.qkCmd = '';
              this.qkScope = '';
              this.showToast(mt('mobile.tools.saved'));
            })
          if (this.quick.length === 0) {
            EText({ content: mt('mobile.tools.empty'), fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
              .width('100%')
              .margin({ top: 14 })
          } else {
            ForEach(this.quick, (q: QuickCmd, idx: number) => {
              Row() {
                Column() {
                  EText({ content: q.cmd, fsize: 14, color: AppTheme.c('text-primary'), lines: 1 })
                  EText({ content: q.scope.length === 0 ? '*' : q.scope, fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                this.miniBtn('↑', '#334155', (): void => {
                  this.swapQuick(idx, -1);
                })
                this.miniBtn('↓', '#334155', (): void => {
                  this.swapQuick(idx, 1);
                })
                this.miniBtn(mt('mobile.tools.del'), '#7F1D1D', (): void => {
                  this.quick.splice(idx, 1);
                  this.quick = this.quick.slice();
                  this.saveQuick();
                })
              }
              .width('100%')
              .height(56)
              .padding({ left: 12, right: 4 })
              .margin({ top: 6 })
              .borderRadius(12)
              .backgroundColor(AppTheme.c('bg-elevated'))
            }, (q: QuickCmd) => `${q.id}:${q.cmd}`)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 20 })
      }
      .layoutWeight(1)
      .scrollable(ScrollDirection.Vertical)
    }
    .width('100%')
    .layoutWeight(1)
  }

  private swapQuick(idx: number, delta: number): void {
    const ni = idx + delta;
    if (ni < 0 || ni >= this.quick.length) {
      return;
    }
    const tmp = this.quick[idx];
    this.quick[idx] = this.quick[ni];
    this.quick[ni] = tmp;
    this.quick = this.quick.slice();
    this.saveQuick();
  }

  /* ---------- 批量广播 ---------- */

  @Builder
  broadcastPanel() {
    Column() {
      Scroll() {
        Column() {
          this.fieldLabel(mt('mobile.tools.bcCandidates'))
          this.textInput('web-prod-01, db-01', 'bcInput', (v: string) => {
            this.bcInput = v;
          })
          Button(mt('mobile.tools.save'))
            .constraintSize({ minWidth: 120 })
            .height(44)
            .width('100%')
            .margin({ top: 10 })
            .backgroundColor('#334155')
            .onClick(() => {
              const parts = this.bcInput.split(',');
              const kept: string[] = [];
              for (let i = 0; i < parts.length; i++) {
                const s = parts[i].trim();
                if (s.length > 0 && kept.indexOf(s) < 0) {
                  kept.push(s);
                }
              }
              this.bcCandidates = kept;
              // 已选项收缩到候选集合
              const sel: string[] = [];
              for (let i = 0; i < this.bcSelected.length; i++) {
                if (kept.indexOf(this.bcSelected[i]) >= 0) {
                  sel.push(this.bcSelected[i]);
                }
              }
              this.bcSelected = sel;
              this.saveBroadcast();
              this.showToast(mt('mobile.tools.saved'));
            })
          this.noteBar(mt('mobile.tools.bcTodo'))
          if (this.bcCandidates.length === 0) {
            EText({ content: mt('mobile.tools.bcEmpty'), fsize: 12, color: AppTheme.c('text-muted'), lines: 4 })
              .width('100%')
              .margin({ top: 14 })
          } else {
            Row() {
              Text(`${mt('mobile.tools.bcSelected')} ${this.bcSelected.length}`).fontSize(12).fontColor(AppTheme.c('text-secondary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              this.miniBtn(mt('mobile.tools.bcAll'), '#14532D', (): void => {
                this.bcSelected = this.bcCandidates.slice();
                this.saveBroadcast();
              })
              this.miniBtn(mt('mobile.tools.bcNone'), '#334155', (): void => {
                this.bcSelected = [];
                this.saveBroadcast();
              })
            }
            .width('100%')
            .margin({ top: 12 })
            ForEach(this.bcCandidates, (label: string) => {
              Row() {
                Text(this.bcSelected.indexOf(label) >= 0 ? '☑' : '☐').fontSize(16).fontColor(AppTheme.c('accent-text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width(28)
                EText({ content: label, fsize: 14, color: AppTheme.c('text-primary'), lines: 1 })
                  .layoutWeight(1)
                  .margin({ left: 8 })
              }
              .width('100%')
              .height(52)
              .padding({ left: 12, right: 12 })
              .margin({ top: 4 })
              .borderRadius(10)
              .backgroundColor(AppTheme.c('bg-elevated'))
              .onClick(() => {
                const i = this.bcSelected.indexOf(label);
                if (i >= 0) {
                  this.bcSelected.splice(i, 1);
                } else {
                  this.bcSelected = this.bcSelected.concat([label]);
                }
                this.saveBroadcast();
              })
            }, (label: string) => `${label}:${this.bcSelected.indexOf(label) >= 0}`)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 20 })
      }
      .layoutWeight(1)
      .scrollable(ScrollDirection.Vertical)
    }
    .width('100%')
    .layoutWeight(1)
  }

  /* ---------- 延迟监控 ---------- */

  @Builder
  pingPanel() {
    Column() {
      Scroll() {
        Column() {
          Row() {
            Column() {
              this.fieldLabel(mt('mobile.tools.pingHost'))
            }
            .layoutWeight(1)
            .margin({ right: 8 })
            Column() {
              this.fieldLabel(mt('mobile.tools.pingPort'))
            }
            .width(90)
          }
          .width('100%')
          Row() {
            TextInput({ text: this.pgHost, placeholder: '1.2.3.4' })
              .height(44)
              .fontSize(14)
              .backgroundColor(AppTheme.c('bg-primary'))
              .layoutWeight(1)
              .onChange((v: string) => {
                this.pgHost = v;
              })
            TextInput({ text: this.pgPort, placeholder: '22' })
              .height(44)
              .fontSize(14)
              .backgroundColor(AppTheme.c('bg-primary'))
              .width(90)
              .margin({ left: 8 })
              .onChange((v: string) => {
                this.pgPort = v;
              })
            Button(mt('mobile.tools.add'))
              .constraintSize({ minWidth: 64 })
              .height(44)
              .fontSize(13)
              .margin({ left: 8 })
              .backgroundColor(AppTheme.c('accent-strong'))
              .onClick(() => {
                if (this.pgHost.trim().length === 0) {
                  this.showToast(mt('mobile.tools.toastInvalid'));
                  return;
                }
                const p: PingHost = {
                  id: newId('pg'), host: this.pgHost.trim(),
                  port: this.parseIntOr(this.pgPort, 22),
                  lastMs: 0, ok: false, measured: false, measuring: false,
                };
                this.pings = this.pings.concat([p]);
                this.savePing();
                this.pgHost = '';
                this.showToast(mt('mobile.tools.saved'));
              })
          }
          .width('100%')
          EText({ content: mt('mobile.tools.pingNote'), fsize: 11, color: AppTheme.c('text-muted'), lines: 3 })
            .width('100%')
            .margin({ top: 8 })
          if (this.pings.length === 0) {
            EText({ content: mt('mobile.tools.empty'), fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
              .width('100%')
              .margin({ top: 12 })
          } else {
            ForEach(this.pings, (p: PingHost, idx: number) => {
              Row() {
                Column() {
                  EText({ content: `${p.host}:${p.port}`, fsize: 14, color: AppTheme.c('text-primary'), lines: 1 })
                  EText({ content: !p.measured ? '—'
                    : (p.measuring ? mt('mobile.tools.pingMeasuring')
                      : (p.ok ? `${mt('mobile.tools.pingOk')} · ${p.lastMs}${mt('mobile.tools.pingMs')}`
                        : mt('mobile.tools.pingFail'))),
                    fsize: 11, color: !p.measured ? AppTheme.c('text-muted')
                      : (p.measuring ? AppTheme.c('warning') : (p.ok ? AppTheme.c('accent-text') : AppTheme.c('danger'))), lines: 1 })
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                // 延迟条（相对 300ms 满量程）
                Blank()
                  .width(p.ok && p.lastMs > 0 ? `${Math.max(6, Math.min(100, Math.round(p.lastMs / 3)))}%` : '0%')
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor(p.ok ? (p.lastMs < 100 ? AppTheme.c('accent-text') : (p.lastMs < 300 ? AppTheme.c('warning') : AppTheme.c('danger'))) : '#334155')
                  .margin({ right: 8 })
                this.miniBtn(mt('mobile.tools.pingMeasure'), '#1E3A8A', (): void => {
                  this.measureOne(p);
                })
                this.miniBtn(mt('mobile.tools.del'), '#7F1D1D', (): void => {
                  this.pings.splice(idx, 1);
                  this.pings = this.pings.slice();
                  this.savePing();
                })
              }
              .width('100%')
              .height(60)
              .padding({ left: 12, right: 4 })
              .margin({ top: 6 })
              .borderRadius(12)
              .backgroundColor(AppTheme.c('bg-elevated'))
            }, (p: PingHost) => `${p.id}:${p.lastMs}:${p.ok}:${p.measuring}`)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 20 })
      }
      .layoutWeight(1)
      .scrollable(ScrollDirection.Vertical)
    }
    .width('100%')
    .layoutWeight(1)
  }
}
