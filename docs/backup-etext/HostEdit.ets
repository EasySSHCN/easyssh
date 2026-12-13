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

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.UIAbilityContext;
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
      latency: this.rec.latency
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

  @Builder
  sectionHead(idx: number, title: string, expanded: boolean) {
    Row({ space: 8 }) {
      Text(expanded ? '▾' : '▸')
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

  @Builder
  input(text: string, ph: string, cb: (v: string) => void) {
    TextInput({ text: text, placeholder: ph })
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

  @Builder
  chip(label: string, selected: boolean, onTap: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(selected ? '#FFFFFF' : AppTheme.c('text-secondary'))
      .backgroundColor(selected ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
      .padding({ left: 14, right: 14, top: 7, bottom: 7 })
      .borderRadius(AppTheme.n('btn-radius'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .onClick(() => {
        onTap();
      })
  }

  build() {
    Stack() {
      Column() {
        // ---- 顶栏 ----
        Row({ space: 8 }) {
          Text('✕')
            .fontSize(18)
            .width(36)
            .height(44)
            .textAlign(TextAlign.Center)
            .fontColor(AppTheme.c('text-secondary'))
            .onClick(() => {
              this.onClose();
            })
          EText({
            content: this.isNew ? t('mobile.hostEdit.newTitle') : t('mobile.hostEdit.editTitle'),
            fsize: 17, weight: FontWeight.Medium, color: AppTheme.c('text-primary')
          })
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
            this.sectionHead(0, t('mobile.hostEdit.grpBasic'), this.expBasic)
            if (this.expBasic) {
              Column() {
                this.label(t('mobile.hostEdit.fName'))
                this.input(this.nameV, t('mobile.hostEdit.namePh'), (v: string) => {
                  this.nameV = v;
                })
                this.label(t('mobile.hostEdit.fHost'))
                this.input(this.hostV, t('mobile.hostEdit.hostPh'), (v: string) => {
                  this.hostV = v;
                })
                Row({ space: 10 }) {
                  Column() {
                    this.label(t('mobile.hostEdit.fPort'))
                    this.input(this.portV, '22', (v: string) => {
                      this.portV = v;
                    })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Column() {
                    this.label(t('mobile.hostEdit.fUser'))
                    this.input(this.userV, t('mobile.hostEdit.userPh'), (v: string) => {
                      this.userV = v;
                    })
                  }
                  .layoutWeight(2)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .margin({ top: 6 })
                this.label(t('mobile.hostEdit.fNote'))
                this.input(this.noteV, t('mobile.hostEdit.notePh'), (v: string) => {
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
                this.input(this.groupV, t('mobile.hostEdit.groupPh'), (v: string) => {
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
            this.sectionHead(1, t('mobile.hostEdit.grpAuth'), this.expAuth)
            if (this.expAuth) {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  this.chip(t('mobile.hostEdit.authPass'), this.authModeV === 'password', (): void => {
                    this.authModeV = 'password'
                  })
                  this.chip(t('mobile.hostEdit.authKey'), this.authModeV === 'key', (): void => {
                    this.authModeV = 'key'
                  })
                  this.chip(t('mobile.hostEdit.authPpk'), this.authModeV === 'ppk', (): void => {
                    this.authModeV = 'ppk'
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
                  this.label(this.authModeV === 'key'
                    ? t('mobile.hostEdit.authKey') : t('mobile.hostEdit.authPpk'))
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
                  this.label(t('mobile.hostEdit.keyPass'))
                  this.input(this.keyPassV, t('mobile.hostEdit.keyPass'), (v: string) => {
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
            this.sectionHead(2, t('mobile.hostEdit.grpAdv'), this.expAdv)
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
                  this.chip(t('mobile.hostEdit.encUtf8'), this.encodingV === 'utf8', (): void => {
                    this.encodingV = 'utf8'
                  })
                  this.chip(t('mobile.hostEdit.encGbk'), this.encodingV === 'gbk', (): void => {
                    this.encodingV = 'gbk'
                  })
                }
                .width('100%')
                this.label(t('mobile.hostEdit.fBootCmd'))
                this.input(this.bootCmdV, t('mobile.hostEdit.bootPh'), (v: string) => {
                  this.bootCmdV = v;
                })
                this.label(t('mobile.hostEdit.fKeepalive'))
                this.input(this.keepaliveV, '0', (v: string) => {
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
            this.sectionHead(3, t('mobile.hostEdit.grpGw'), this.expGw)
            if (this.expGw) {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  this.chip(t('mobile.hostEdit.gwDirect'), this.gwModeV === 'direct', (): void => {
                    this.gwModeV = 'direct'
                  })
                  this.chip(t('mobile.hostEdit.gwVia'), this.gwModeV === 'gateway', (): void => {
                    this.gwModeV = 'gateway'
                  })
                }
                .width('100%')
                if (this.gwModeV === 'gateway') {
                  this.label(t('mobile.hostEdit.gwRes'))
                  this.input(this.gwResV, t('mobile.hostEdit.gwResPh'), (v: string) => {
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
            EText({
              content: this.testMsg,
              fsize: 12,
              color: this.testOk ? AppTheme.c('success') : AppTheme.c('danger'),
              lines: 2
            })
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
