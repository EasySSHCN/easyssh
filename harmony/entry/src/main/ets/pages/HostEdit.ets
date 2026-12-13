/* 新建/编辑连接（docs/mobile-ui-design.md §6.2）：全屏表单四折叠分组。
 *
 * 1 基础：名称/主机/端口/用户名/备注/颜色标签/分组
 * 2 认证：口令 · 私钥 · PPK 三选一（私钥/PPK 文本粘贴；口令带明文切换）
 * 3 高级：连接前自动敲门(SPA) / 编码 / 启动命令 / keepalive
 * 4 网关：直连 · 经网关（资源 ID 留空=用全局网关配置）
 * 底部固定操作条：测试连接 + 保存（48vp 主按钮档）。
 * known_hosts 首连指纹确认弹层：直连测试时展示已存指纹或首连采集语义（§6.2 安全语义）。
 *
 * 存储兼容：复用 HostList 数据层（gateway_cfg preferences + securestore 敏感字段）。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { EText } from '../common/EText';
import { AppTheme } from '../common/Theme';
import { getSecure, setSecure } from '../common/securestore';
import { t, tf } from '../common/i18n';
import { GatewayApi } from '../gateway/GatewayApi';
import { HostRecord, newTemplate, saveHost } from './HostList';

const PREF_NAME: string = 'gateway_cfg';
const TAG: string = 'easyssh-hostedit';

@Component
export struct HostEdit {
  /** 编辑目标（id==='' 表示新建） */
  rec: HostRecord = newTemplate();
  onClose: () => void = () => {
  };
  onSaved: () => void = () => {
  };
  @State nameV: string = '';
  @State hostV: string = '';
  @State portV: string = '22';
  @State userV: string = '';
  @State noteV: string = '';
  @State colorIdx: number = 0;
  @State groupV: string = '';
  @State authModeV: string = 'password';
  @State passV: string = '';
  @State keyV: string = '';
  @State keyPassV: string = '';
  @State showPass: boolean = false;
  @State knockEnabledV: boolean = false;
  @State encodingV: string = 'utf8';
  @State bootCmdV: string = '';
  @State keepaliveV: string = '0';
  @State gwModeV: string = 'direct';
  @State gwResV: string = '';
  @State expBasic: boolean = true;
  @State expAuth: boolean = true;
  @State expAdv: boolean = false;
  @State expGw: boolean = false;
  @State busy: boolean = false;
  @State testMsg: string = '';
  @State testOk: boolean = false;
  @State fpOpen: boolean = false;
  @State fpSavedText: string = '';
  @StorageProp('appThemeMode') themeMode: number = 0;
  private ctx: common.UIAbilityContext | null = null;
  private isNew: boolean = false;
  /** F-38：aboutToAppear 只做首次回填；重入时不得把 authModeV 重置回 rec.authMode */
  private inited: boolean = false;

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.UIAbilityContext;
    if (this.inited) {
      return;
    }
    this.inited = true;
    this.isNew = this.rec.id.length === 0;
    this.nameV = this.rec.name;
    this.hostV = this.rec.host;
    this.portV = this.rec.port > 0 ? String(this.rec.port) : '22';
    this.userV = this.rec.user;
    this.noteV = this.rec.note;
    this.colorIdx = this.rec.colorIdx;
    this.groupV = this.rec.group;
    this.authModeV = this.rec.authMode;
    this.knockEnabledV = this.rec.knockEnabled;
    this.encodingV = this.rec.encoding;
    this.bootCmdV = this.rec.bootCmd;
    this.keepaliveV = String(this.rec.keepalive);
    this.gwModeV = this.rec.gwMode;
    this.gwResV = this.rec.gwResourceId;
    if (this.ctx !== null && !this.isNew) {
      this.passV = getSecure(this.ctx, `host.${this.rec.id}.pass`);
      this.keyV = getSecure(this.ctx, `host.${this.rec.id}.key`);
      this.keyPassV = getSecure(this.ctx, `host.${this.rec.id}.keypass`);
    }
  }

  private toggleSection(idx: number): void {
    if (idx === 0) {
      this.expBasic = !this.expBasic;
    } else if (idx === 1) {
      this.expAuth = !this.expAuth;
    } else if (idx === 2) {
      this.expAdv = !this.expAdv;
    } else {
      this.expGw = !this.expGw;
    }
  }

  private warn(msg: string): void {
    this.testMsg = msg;
    this.testOk = false;
  }

  /**
   * F-38：认证模式切换唯一入口。
   * 只写 @State authModeV（字段区与胶囊选中态都只依赖它）。
   */
  private setAuthMode(m: string): void {
    this.authModeV = m;
  }

  /**
   * 私钥/PPK「从文件导入」（docs/mobile-ui-design.md §6.2：私钥支持 文件导入/粘贴/扫码）。
   * 流程：DocumentViewPicker 选文件（.pem/.key/.ppk/.txt）→ fileIo 读文本 → 校验 →
   * 写入既有 keyV 状态（保存时仍走 save() 的 setSecure(host.<id>.key)，不新增存储）。
   * 校验：≤64KB；内容须含 '-----BEGIN' 或 'PuTTY-User-Key-File'，否则提示可读错误。
   * 所有异常 catch 后提示，不抛出、不崩溃。
   */
  private async importKeyFromFile(): Promise<void> {
    const c: common.UIAbilityContext | null = this.ctx;
    if (c === null) {
      this.warn(t('mobile.hostEdit.importFail'));
      return;
    }
    // ---- 1. 选文件 ----
    let uri: string = '';
    try {
      const opt = new picker.DocumentSelectOptions();
      opt.maxSelectNumber = 1;
      opt.fileSuffixFilters = ['.pem', '.key', '.ppk', '.txt'];
      const vp = new picker.DocumentViewPicker(c);
      const sel: string[] = await vp.select(opt);
      if (sel.length === 0) {
        return;
      }
      uri = sel[0];
    } catch (e) {
      hilog.error(0x0000, TAG, 'pick key file fail: %{public}s', JSON.stringify(e));
      this.warn(t('mobile.hostEdit.importFail'));
      return;
    }
    if (uri.length === 0) {
      return;
    }
    // ---- 2. 读文本（上限 64KB） ----
    let text: string = '';
    let bytes: number = 0;
    try {
      const f = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      try {
        const st = fileIo.statSync(f.fd);
        if (st.size > 65536) {
          this.warn(t('mobile.hostEdit.importTooBig'));
          return;
        }
        bytes = st.size;
        const buf = new ArrayBuffer(st.size);
        fileIo.readSync(f.fd, buf);
        text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      } finally {
        fileIo.closeSync(f.fd);
      }
    } catch (e) {
      hilog.error(0x0000, TAG, 'read key file fail: %{public}s', JSON.stringify(e));
      this.warn(t('mobile.hostEdit.importFail'));
      return;
    }
    // ---- 3. 内容校验 + 写入既有私钥状态 ----
    const body: string = text.trim();
    if (body.indexOf('-----BEGIN') < 0 && body.indexOf('PuTTY-User-Key-File') < 0) {
      this.warn(t('mobile.hostEdit.importBadFmt'));
      return;
    }
    this.keyV = body;
    this.testMsg = tf('mobile.hostEdit.importOk', [`${bytes}`]);
    this.testOk = true;
    hilog.info(0x0000, TAG, 'key import ok: %{public}d bytes', bytes);
  }

  private fieldInvalid(): boolean {
    if (this.nameV.trim().length === 0) {
      this.warn(t('mobile.hostEdit.needName'));
      return true;
    }
    if (this.hostV.trim().length === 0) {
      this.warn(t('mobile.hostEdit.needHost'));
      return true;
    }
    return false;
  }

  /** 测试连接：直连 → known_hosts 首连指纹确认弹层；网关 → GatewayApi 登录校验 */
  private async testConn(): Promise<void> {
    if (this.busy || this.fieldInvalid()) {
      return;
    }
    const port = this.parsePort();
    if (this.gwModeV === 'gateway') {
      await this.testGateway();
      return;
    }
    // 直连：展示已存指纹（无则首连采集语义）
    let fp = '';
    try {
      if (this.ctx !== null) {
        const p = preferences.getPreferencesSync(this.ctx, { name: PREF_NAME });
        const khKey = `kh.${this.hostV.trim()}:${port}`;
        fp = p.getSync(khKey, '') as string;
      }
    } catch (e) {
      fp = '';
    }
    this.fpSavedText = fp.length > 0
      ? tf('mobile.hostEdit.fpSaved', [fp])
      : t('mobile.hostEdit.fpFirst');
    this.fpOpen = true;
  }

  private async testGateway(): Promise<void> {
    if (this.ctx === null) {
      return;
    }
    this.busy = true;
    this.testMsg = '';
    try {
      const p = preferences.getPreferencesSync(this.ctx, { name: PREF_NAME });
      const gwBase = p.getSync('gw.base', 'https://easyssh.cn') as string;
      const gwAuth = p.getSync('gw.auth', 'token') as string;
      const gwUser = p.getSync('gw.username', '') as string;
      const gwRes = this.gwResV.trim().length > 0 ? this.gwResV.trim() : (p.getSync('gw.resourceId', '') as string);
      // 长期 token 在 securestore（gw.token 已迁出 preferences 明文）
      const lo = await GatewayApi.login(gwBase, gwAuth, getSecure(this.ctx, 'gw.token'),
        gwUser, getSecure(this.ctx, 'gw.password'), gwRes, '');
      if (lo.ok) {
        this.testMsg = t('mobile.hostEdit.testGwOk');
        this.testOk = true;
      } else {
        this.warn(tf('mobile.hostEdit.testFail', [`${lo.errKind}: ${lo.message}`]));
      }
    } catch (e) {
      this.warn(tf('mobile.hostEdit.testFail', [(e as Error).message]));
    } finally {
      this.busy = false;
    }
  }

  private parsePort(): number {
    const n = parseInt(this.portV);
    return Number.isFinite(n) && n > 0 ? n : 22;
  }

  private save(): void {
    if (this.ctx === null || this.fieldInvalid()) {
      return;
    }
    const id = this.isNew ? `host_${Date.now()}` : this.rec.id;
    const keep = parseInt(this.keepaliveV);
    const r: HostRecord = {
      id: id,
      name: this.nameV.trim(),
      host: this.hostV.trim(),
      port: this.parsePort(),
      user: this.userV.trim(),
      note: this.noteV.trim(),
      colorIdx: this.colorIdx,
      group: this.groupV.trim(),
      authMode: this.authModeV,
      knockEnabled: this.knockEnabledV,
      encoding: this.encodingV,
      bootCmd: this.bootCmdV.trim(),
      keepalive: Number.isFinite(keep) && keep > 0 ? keep : 0,
      gwMode: this.gwModeV,
      gwResourceId: this.gwResV.trim(),
      status: this.rec.status,
      latency: this.rec.latency,
      updatedAt: this.rec.updatedAt // C-03：saveHost 会重打 mtime
    };
    saveHost(this.ctx, r);
    // 敏感字段：空串视为清除（setSecure 语义与 ConfigPage 一致）
    setSecure(this.ctx, `host.${id}.pass`, this.passV);
    setSecure(this.ctx, `host.${id}.key`, this.keyV);
    setSecure(this.ctx, `host.${id}.keypass`, this.keyPassV);
    hilog.info(0, TAG, 'host saved %{public}s (%{public}s)', id, r.name);
    this.onSaved();
  }

  /* ---------- Builders ---------- */

  /** N-1（2026-12-12）：折叠态唯一读取点。@Builder 不再接收 expanded 值快照，
   *  Builder 内直接读 @State（expBasic/expAuth/expAdv/expGw）。 */
  private sectionOpen(idx: number): boolean {
    if (idx === 0) {
      return this.expBasic;
    }
    if (idx === 1) {
      return this.expAuth;
    }
    if (idx === 2) {
      return this.expAdv;
    }
    return this.expGw;
  }

  /**
   * N-1：sectionHead(idx, title) —— 形参只剩常量（idx 序号、title 文案）。
   * ArkUI 按值传参会把 boolean 快照钉在 Builder 节点上，expXxx 变更后箭头不刷新；
   * 因此折叠态改为在 Builder 内直接读 this.sectionOpen(idx)（即 @State 本体）。
   */
  @Builder
  sectionHead(idx: number, title: string) {
    Row({ space: 8 }) {
      Text(this.sectionOpen(idx) ? '▾' : '▸')
        .fontSize(14)
        .width(20)
        .fontColor(AppTheme.c('accent'))
      EText({ content: title, fsize: 15, weight: FontWeight.Medium, color: AppTheme.c('text-primary') })
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.toggleSection(idx);
    })
  }

  @Builder
  label(text: string) {
    Text(text)
      .fontSize(12)
      .fontColor(AppTheme.c('text-muted'))
      .margin({ top: 10, bottom: 4 })
      .width('100%');
  }

  /**
   * B（v5.3.9）：输入框受控值唯一读取点。
   * 形参只有字段键（常量 'name'/'host'/…），Builder 内按键直接读对应 @State，
   * 避免把 @State 字符串快照按值钉在 Builder 节点上（快照不随状态刷新）。
   */
  private fieldValue(field: string): string {
    if (field === 'name') {
      return this.nameV;
    }
    if (field === 'host') {
      return this.hostV;
    }
    if (field === 'port') {
      return this.portV;
    }
    if (field === 'user') {
      return this.userV;
    }
    if (field === 'note') {
      return this.noteV;
    }
    if (field === 'group') {
      return this.groupV;
    }
    if (field === 'keyPass') {
      return this.keyPassV;
    }
    if (field === 'bootCmd') {
      return this.bootCmdV;
    }
    if (field === 'keepalive') {
      return this.keepaliveV;
    }
    return this.gwResV;
  }

  /** B：input(field, ph, cb) —— 形参只剩常量字段键、占位常量与回调；受控值在 Builder 内读。 */
  @Builder
  input(field: string, ph: string, cb: (v: string) => void) {
    TextInput({ text: this.fieldValue(field), placeholder: ph })
      .onChange((v: string) => {
        cb(v);
      })
      .height(42)
      .backgroundColor(AppTheme.c('bg-secondary'))
      .borderColor(AppTheme.c('bg-elevated'))
      .borderWidth(1)
      .borderRadius(AppTheme.n('btn-radius'))
      .fontColor(AppTheme.c('text-primary'))
      .placeholderColor(AppTheme.c('text-muted'))
  }

  // F-38 已删除 @Builder chip(label, selected, onTap, mode)：
  // 按值传参时状态变量变化不会刷新该 Builder 内 UI（选中色不跟随），且易被误复用。
  // 胶囊统一改为内联 Row{Text} + onClick，颜色/选中态直接读 @State（见 build() 认证/高级/网关三组）。

  build() {
    Stack() {
      Column() {
        // ---- 顶栏 ----
        Row({ space: 8 }) {
          Row() {
            Text('✕')
              .fontSize(18)
              .height(44)
              .textAlign(TextAlign.Center)
              .fontColor(AppTheme.c('text-secondary'))
          }
          .width(36).height(44).justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.onClose();
          })
          Text(this.isNew ? t('mobile.hostEdit.newTitle') : t('mobile.hostEdit.editTitle')).fontSize(17).fontColor(AppTheme.c('text-primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontWeight(FontWeight.Medium)
        }
        .width('100%')
        .height(52)
        .padding({ left: 8, right: 16 })
        .alignItems(VerticalAlign.Center)

      // ---- 表单滚动区 ----
      Scroll() {
        Column() {
          // ===== 1 基础 =====
          Column() {
            this.sectionHead(0, t('mobile.hostEdit.grpBasic'))
            if (this.expBasic) {
              Column() {
                this.label(t('mobile.hostEdit.fName'))
                this.input('name', t('mobile.hostEdit.namePh'), (v: string) => {
                  this.nameV = v;
                })
                this.label(t('mobile.hostEdit.fHost'))
                this.input('host', t('mobile.hostEdit.hostPh'), (v: string) => {
                  this.hostV = v;
                })
                Row({ space: 10 }) {
                  Column() {
                    this.label(t('mobile.hostEdit.fPort'))
                    this.input('port', '22', (v: string) => {
                      this.portV = v;
                    })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Column() {
                    this.label(t('mobile.hostEdit.fUser'))
                    this.input('user', t('mobile.hostEdit.userPh'), (v: string) => {
                      this.userV = v;
                    })
                  }
                  .layoutWeight(2)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .margin({ top: 6 })
                this.label(t('mobile.hostEdit.fNote'))
                this.input('note', t('mobile.hostEdit.notePh'), (v: string) => {
                  this.noteV = v;
                })
                this.label(t('mobile.hostEdit.fColor'))
                Row({ space: 10 }) {
                  ForEach(AppTheme.tagColors(), (c: string, i: number) => {
                    Circle({ width: 24, height: 24 })
                      .fill(c)
                      .fillOpacity(this.colorIdx === i ? 1 : 0.45)
                      .stroke(this.colorIdx === i ? AppTheme.c('text-primary') : c)
                      .strokeWidth(this.colorIdx === i ? 2 : 0)
                      .onClick(() => {
                        this.colorIdx = i;
                      })
                  }, (c: string) => c)
                }
                .width('100%')
                this.label(t('mobile.hostEdit.fGroup'))
                this.input('group', t('mobile.hostEdit.groupPh'), (v: string) => {
                  this.groupV = v;
                })
              }
              .width('100%')
              .padding({ left: 12, right: 12, bottom: 10 })
              .alignItems(HorizontalAlign.Start)
            }
          }
          .width('100%')
          .margin({ bottom: 10 })
          .borderRadius(AppTheme.n('card-radius'))
          .backgroundColor(AppTheme.c('bg-elevated'))
          .alignItems(HorizontalAlign.Start)

          // ===== 2 认证 =====
          Column() {
            this.sectionHead(1, t('mobile.hostEdit.grpAuth'))
            if (this.expAuth) {
              Column({ space: 8 }) {
                // F-38 修法：三个认证胶囊内联渲染，选中态与字段区都只读 @State authModeV。
                // 不再经 @Builder chip(...) 按值捕获 selected/onTap —— 按值传参时状态变化不会刷新该 Builder 内 UI。
                Row({ space: 8 }) {
                  Row() {
                    Text(t('mobile.hostEdit.authPass'))
                      .fontSize(13)
                      .fontColor(this.authModeV === 'password' ? '#FFFFFF' : AppTheme.c('text-secondary'))
                      .backgroundColor(this.authModeV === 'password' ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(AppTheme.n('btn-radius'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .id('f38-chip-password')
                  .onClick(() => {
                    this.setAuthMode('password');
                  })
                  Row() {
                    Text(t('mobile.hostEdit.authKey'))
                      .fontSize(13)
                      .fontColor(this.authModeV === 'key' ? '#FFFFFF' : AppTheme.c('text-secondary'))
                      .backgroundColor(this.authModeV === 'key' ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(AppTheme.n('btn-radius'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .id('f38-chip-key')
                  .onClick(() => {
                    this.setAuthMode('key');
                  })
                  Row() {
                    Text(t('mobile.hostEdit.authPpk'))
                      .fontSize(13)
                      .fontColor(this.authModeV === 'ppk' ? '#FFFFFF' : AppTheme.c('text-secondary'))
                      .backgroundColor(this.authModeV === 'ppk' ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(AppTheme.n('btn-radius'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .id('f38-chip-ppk')
                  .onClick(() => {
                    this.setAuthMode('ppk');
                  })
                }
                .width('100%')
                if (this.authModeV === 'password') {
                  this.label(t('mobile.hostEdit.authPass'))
                  Row({ space: 8 }) {
                    TextInput({ text: this.passV, placeholder: t('mobile.hostEdit.passPh') })
                      .type(this.showPass ? InputType.Normal : InputType.Password)
                      .onChange((v: string) => {
                        this.passV = v;
                      })
                      .height(42)
                      .layoutWeight(1)
                      .backgroundColor(AppTheme.c('bg-secondary'))
                      .borderColor(AppTheme.c('bg-elevated'))
                      .borderWidth(1)
                      .borderRadius(AppTheme.n('btn-radius'))
                      .fontColor(AppTheme.c('text-primary'))
                      .placeholderColor(AppTheme.c('text-muted'))
                    Button(this.showPass ? t('mobile.hostEdit.hidePass') : t('mobile.hostEdit.showPass'))
                      .fontSize(12)
                      .height(42)
                      .backgroundColor(AppTheme.c('bg-secondary'))
                      .fontColor(AppTheme.c('text-secondary'))
                      .onClick(() => {
                        this.showPass = !this.showPass;
                      })
                  }
                  .width('100%')
                } else {
                  // B（v5.3.9）：标题文案直接读 @State（不再按值传给 @Builder ——
                  // key↔ppk 切换时 if 分支不变，按值快照会钉住旧文案）。
                  Text(this.authModeV === 'key'
                    ? t('mobile.hostEdit.authKey') : t('mobile.hostEdit.authPpk'))
                    .fontSize(12)
                    .fontColor(AppTheme.c('text-muted'))
                    .margin({ top: 10, bottom: 4 })
                    .width('100%')
                  TextArea({ text: this.keyV,
                    placeholder: this.authModeV === 'key'
                      ? t('mobile.hostEdit.keyPh') : t('mobile.hostEdit.ppkPh') })
                    .onChange((v: string) => {
                      this.keyV = v;
                    })
                    .height(96)
                    .backgroundColor(AppTheme.c('bg-secondary'))
                    .borderColor(AppTheme.c('bg-elevated'))
                    .borderWidth(1)
                    .borderRadius(AppTheme.n('btn-radius'))
                    .fontColor(AppTheme.c('text-primary'))
                    .placeholderColor(AppTheme.c('text-muted'))
                  // 从文件导入：真机上 Text/Button 的 onClick 常不触发，故用 Row{Text}+onClick
                  Row({ space: 6 }) {
                    Text('📄')
                      .fontSize(13)
                    Text(t('mobile.hostEdit.importKey'))
                      .fontSize(13)
                      .fontColor(AppTheme.c('accent'))
                  }
                  .height(34)
                  .padding({ left: 10, right: 12 })
                  .margin({ top: 6 })
                  .borderRadius(AppTheme.n('btn-radius'))
                  .border({ width: 1, color: AppTheme.c('accent') })
                  .backgroundColor(AppTheme.c('bg-secondary'))
                  .justifyContent(FlexAlign.Center)
                  .onClick(() => {
                    this.importKeyFromFile();
                  })
                  this.label(t('mobile.hostEdit.keyPass'))
                  this.input('keyPass', t('mobile.hostEdit.keyPass'), (v: string) => {
                    this.keyPassV = v;
                  })
                }
              }
              .width('100%')
              .padding({ left: 12, right: 12, bottom: 10 })
              .alignItems(HorizontalAlign.Start)
            }
          }
          .width('100%')
          .margin({ bottom: 10 })
          .borderRadius(AppTheme.n('card-radius'))
          .backgroundColor(AppTheme.c('bg-elevated'))
          .alignItems(HorizontalAlign.Start)

          // ===== 3 高级 =====
          Column() {
            this.sectionHead(2, t('mobile.hostEdit.grpAdv'))
            if (this.expAdv) {
              Column() {
                Row({ space: 8 }) {
                  Text(t('mobile.hostEdit.advKnock'))
                    .fontSize(14)
                    .fontColor(AppTheme.c('text-primary'))
                    .layoutWeight(1)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Toggle({ type: ToggleType.Switch, isOn: this.knockEnabledV })
                    .selectedColor(AppTheme.c('accent'))
                    .onChange((on: boolean) => {
                      this.knockEnabledV = on;
                    })
                }
                .width('100%')
                Text(t('mobile.hostEdit.knockNote'))
                  .fontSize(11)
                  .fontColor(AppTheme.c('text-muted'))
                  .width('100%')
                  .margin({ top: 2 })
                this.label(t('mobile.hostEdit.fEncoding'))
                Row({ space: 8 }) {
                  Row() {
                    Text(t('mobile.hostEdit.encUtf8'))
                      .fontSize(13)
                      .fontColor(this.encodingV === 'utf8' ? '#FFFFFF' : AppTheme.c('text-secondary'))
                      .backgroundColor(this.encodingV === 'utf8' ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(AppTheme.n('btn-radius'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .onClick(() => {
                    this.encodingV = 'utf8';
                  })
                  Row() {
                    Text(t('mobile.hostEdit.encGbk'))
                      .fontSize(13)
                      .fontColor(this.encodingV === 'gbk' ? '#FFFFFF' : AppTheme.c('text-secondary'))
                      .backgroundColor(this.encodingV === 'gbk' ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(AppTheme.n('btn-radius'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .onClick(() => {
                    this.encodingV = 'gbk';
                  })
                }
                .width('100%')
                this.label(t('mobile.hostEdit.fBootCmd'))
                this.input('bootCmd', t('mobile.hostEdit.bootPh'), (v: string) => {
                  this.bootCmdV = v;
                })
                this.label(t('mobile.hostEdit.fKeepalive'))
                this.input('keepalive', '0', (v: string) => {
                  this.keepaliveV = v;
                })
              }
              .width('100%')
              .padding({ left: 12, right: 12, bottom: 10 })
              .alignItems(HorizontalAlign.Start)
            }
          }
          .width('100%')
          .margin({ bottom: 10 })
          .borderRadius(AppTheme.n('card-radius'))
          .backgroundColor(AppTheme.c('bg-elevated'))
          .alignItems(HorizontalAlign.Start)

          // ===== 4 网关 =====
          Column() {
            this.sectionHead(3, t('mobile.hostEdit.grpGw'))
            if (this.expGw) {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Row() {
                    Text(t('mobile.hostEdit.gwDirect'))
                      .fontSize(13)
                      .fontColor(this.gwModeV === 'direct' ? '#FFFFFF' : AppTheme.c('text-secondary'))
                      .backgroundColor(this.gwModeV === 'direct' ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(AppTheme.n('btn-radius'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .id('f38-chip-gw-direct')
                  .onClick(() => {
                    this.gwModeV = 'direct';
                  })
                  Row() {
                    Text(t('mobile.hostEdit.gwVia'))
                      .fontSize(13)
                      .fontColor(this.gwModeV === 'gateway' ? '#FFFFFF' : AppTheme.c('text-secondary'))
                      .backgroundColor(this.gwModeV === 'gateway' ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
                      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                      .borderRadius(AppTheme.n('btn-radius'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .id('f38-chip-gw-via')
                  .onClick(() => {
                    this.gwModeV = 'gateway';
                  })
                }
                .width('100%')
                if (this.gwModeV === 'gateway') {
                  this.label(t('mobile.hostEdit.gwRes'))
                  this.input('gwRes', t('mobile.hostEdit.gwResPh'), (v: string) => {
                    this.gwResV = v;
                  })
                  Text(t('mobile.hostEdit.gwNeedCfg'))
                    .fontSize(11)
                    .fontColor(AppTheme.c('warning'))
                    .width('100%')
                    .margin({ top: 4 })
                }
              }
              .width('100%')
              .padding({ left: 12, right: 12, bottom: 10 })
              .alignItems(HorizontalAlign.Start)
            }
          }
          .width('100%')
          .margin({ bottom: 16 })
          .borderRadius(AppTheme.n('card-radius'))
          .backgroundColor(AppTheme.c('bg-elevated'))
          .alignItems(HorizontalAlign.Start)

          // ---- 校验/测试结果 ----
          if (this.testMsg.length > 0) {
            Text(this.testMsg).fontSize(12).fontColor(this.testOk ? AppTheme.c('success') : AppTheme.c('danger')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ bottom: 10 })
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 16 })
        .alignItems(HorizontalAlign.Start)
        .constraintSize({ minWidth: '100%' })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)

      // ---- 底部固定操作条：测试连接 + 保存（主按钮 48vp） ----
      Row({ space: 10 }) {
        Button(t('mobile.hostEdit.btnTest'))
          .fontSize(15)
          .height(AppTheme.n('btn-primary-h'))
          .layoutWeight(1)
          .backgroundColor(AppTheme.c('bg-secondary'))
          .borderColor(AppTheme.c('bg-elevated'))
          .borderWidth(1)
          .fontColor(AppTheme.c('accent'))
          .enabled(!this.busy)
          .onClick(() => {
            this.testConn();
          })
        Button(t('mobile.hostEdit.btnSave'))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .height(AppTheme.n('btn-primary-h'))
          .layoutWeight(1)
          .backgroundColor(AppTheme.c('accent-strong'))
          .fontColor('#FFFFFF')
          .enabled(!this.busy)
          .onClick(() => {
            this.save();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .backgroundColor(AppTheme.c('bg-secondary'))
      .border({ width: { top: 1 }, color: AppTheme.c('bg-elevated') })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.c('bg-primary'))

    // known_hosts 首连指纹确认弹层（覆盖层）
      if (this.fpOpen) {
        Column() {
          Blank()
            .onClick(() => {
              this.fpOpen = false;
            })
          Column({ space: 12 }) {
            Text('🛡')
              .fontSize(28)
            Text(t('mobile.hostEdit.fpTitle'))
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.c('text-primary'))
            Text(tf('mobile.hostEdit.fpBodyHost', [`${this.userV}@${this.hostV}:${this.parsePort()}`]))
              .fontSize(13)
              .fontColor(AppTheme.c('text-secondary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.fpSavedText)
              .fontSize(12)
              .fontColor(AppTheme.c('text-muted'))
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Row({ space: 10 }) {
              Button(t('mobile.hostEdit.fpReject'))
                .fontSize(14)
                .height(AppTheme.n('target-min'))
                .layoutWeight(1)
                .backgroundColor(AppTheme.c('bg-secondary'))
                .borderColor(AppTheme.c('danger'))
                .borderWidth(1)
                .fontColor(AppTheme.c('danger'))
                .onClick(() => {
                  this.fpOpen = false;
                  this.warn(t('mobile.hostEdit.fpReject'));
                })
              Button(t('mobile.hostEdit.fpAccept'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .height(AppTheme.n('target-min'))
                .layoutWeight(1)
                .backgroundColor(AppTheme.c('accent-strong'))
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.fpOpen = false;
                  this.testMsg = t('mobile.hostEdit.testLocal');
                  this.testOk = true;
                })
            }
            .width('100%')
          }
          .width('86%')
          .padding(16)
          .margin({ bottom: 24 })
          .borderRadius(AppTheme.n('card-radius'))
          .backgroundColor(AppTheme.c('bg-elevated'))
          .onClick(() => {
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }
}
