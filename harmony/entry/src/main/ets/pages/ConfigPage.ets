/* EasySSH 鸿蒙 · 网关配置页（未配置态表单）。
 * 对齐官网 gw-admin.html 自助凭据口径：
 * - 认证方式 Token (JWT)：粘贴 gw-admin「签发 token」产出的长期凭据（生产推荐，
 *   网关 auth.rs 仅此路径在生产开放；username/password 仅 dev_mode 闸门内放行）
 * - 资源 ID：gw-admin 签发结果中的 resource_id，或「获取资源列表」（需先登录成功）
 * - OTP：可选 6 位动态码（网关 [users.x] 配置了 totp_secret 时必填）
 * 保存即写入 preferences（gw.* 键）并切到终端态。
 *
 * 2.1 token 生命周期治理：
 * - 顶部「重新签发」引导卡：preferences gw.tokenInvalid=true 时出现（来源：本页测试连接
 *   分类或 TerminalPage/GatewayBridge 网关连接失败标记），含 gw-admin 直链按钮；
 * - Token 说明文案对齐 auth.rs 实读：长期 token 仅在登录时校验并重签 600s 短期会话 JWT
 *   （DEFAULT_TOKEN_TTL，auth.rs 测试 assert "短期语义 600s"），有效凭据无需重复填写；
 * - otp_required → gw.otpRequired=true → OTP 栏高亮并提示。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { mediaquery, display } from '@kit.ArkUI';
import { GatewayApi, ResourceItem } from '../gateway/GatewayApi';

const PREF_NAME = 'gateway_cfg';
const GW_ADMIN_URL = 'https://easyssh.cn/gw-admin.html';
const TAG = 'easyssh-config';

// ⚠️ 调试 bootstrap（R-20261202 联调专用）：6 小时短期凭据、次日自然过期。
// 首个正式发布前移除此常量与 aboutToAppear 预填逻辑。
const EMU_BOOTSTRAP_TOKEN = 'eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJjdG9AdHJhZS5lbWFpbCIsInJvbGVzIjpbInVzZXIiXSwiaWF0IjoxNzk2MjE3NDI2LCJleHAiOjE3OTYyMzkwMjYsImlzcyI6ImVhc3lzc2gtZ2F0ZXdheSJ9.00ytECW4DDbkQkEiYSjRhoHvipn3OFEfrJxtso2uBOE';
const EMU_BOOTSTRAP_RESOURCE = 'ssh-la01';

@Component
export struct ConfigPage {
  @Link configured: boolean;
  @State base: string = 'https://easyssh.cn';
  @State authType: string = 'token';
  @State token: string = '';
  @State username: string = '';
  @State password: string = '';
  @State resourceId: string = '';
  @State otp: string = '';
  @State resources: ResourceItem[] = [];
  @State busy: boolean = false;
  @State result: string = '';
  @State resultJwt: string = '';
  // 2.1：重新签发引导卡 / OTP 高亮（preferences gw.tokenInvalid / gw.otpRequired 驱动）
  @State showReissueCard: boolean = false;
  @State otpHighlight: boolean = false;
  // 横竖屏断点：宽 ≥600vp（横屏手机/平板/桌面）时表单两列网格；<600vp 单列堆叠
  @State isWide: boolean = false;
  private mqListener: mediaquery.MediaQueryListener | null = null;

  aboutToAppear(): void {
    if (this.token.length === 0 && EMU_BOOTSTRAP_TOKEN.length > 0) {
      this.token = EMU_BOOTSTRAP_TOKEN;
      this.resourceId = EMU_BOOTSTRAP_RESOURCE;
    }
    // 2.1：读取跨页标记（TerminalPage/GatewayBridge 置位）
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
      this.showReissueCard = prefs.getSync('gw.tokenInvalid', false) as boolean;
      this.otpHighlight = prefs.getSync('gw.otpRequired', false) as boolean;
    } catch (e) {
    }
    this.initBreakpoint();
  }

  aboutToDisappear(): void {
    if (this.mqListener !== null) {
      this.mqListener.off('change');
      this.mqListener = null;
    }
  }

  /** 断点监听：min-width 600vp → isWide（横屏手机/平板两列表单）；旋转/窗口 resize 由系统重算并回调 */
  private initBreakpoint(): void {
    try {
      this.mqListener = mediaquery.matchMediaSync('(min-width: 600vp)');
      this.mqListener.on('change', (res: mediaquery.MediaQueryResult) => {
        this.isWide = res.matches;
        this.logBreakpoint('change');
      });
      this.isWide = this.mqListener.matches;
      this.logBreakpoint('init');
    } catch (e) {
      hilog.warn(0, TAG, 'mediaquery init failed: %{public}s', (e as Error).message);
    }
  }

  /** hilog 断点证据：当前 isWide + 显示器物理宽高 + 密度（旋转/resize 时输出） */
  private logBreakpoint(when: string): void {
    try {
      const d = display.getDefaultDisplaySync();
      hilog.info(0, TAG,
        'bp[%{public}s] wide=%{public}s display=%{public}dx%{public}d density=%{public}f',
        when, String(this.isWide), d.width, d.height, d.densityPixels);
    } catch (e) {
      hilog.warn(0, TAG, 'bp log failed: %{public}s', (e as Error).message);
    }
  }

  private prefs(): preferences.Preferences {
    const ctx = getContext(this) as common.UIAbilityContext;
    return preferences.getPreferencesSync(ctx, { name: PREF_NAME });
  }

  private clearGatewayFlags(): void {
    try {
      const p = this.prefs();
      p.putSync('gw.tokenInvalid', false);
      p.putSync('gw.otpRequired', false);
      p.flush();
    } catch (e) {
    }
    this.showReissueCard = false;
    this.otpHighlight = false;
  }

  /** 2.1：gw-admin 直链（浏览器打开；失败则把链接展示在结果栏供复制） */
  private openGwAdmin(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.openLink(GW_ADMIN_URL).catch(() => {
      this.result = `✘ 无法打开浏览器，请手动访问：${GW_ADMIN_URL}`;
    });
  }

  private async ensureLogin(): Promise<boolean> {
    const lo = await GatewayApi.login(this.base, this.authType, this.token,
      this.username, this.password, this.resourceId, this.otp);
    if (lo.ok) {
      this.resultJwt = lo.jwt;
      this.result = `✔ ${lo.errKind === '' ? lo.message : ''}`;
      this.clearGatewayFlags();
      return true;
    }
    this.resultJwt = '';
    this.result = `✘ ${lo.errKind}: ${lo.message}`;
    // 2.1a：失败分类驱动（本页即时呈现 + 持久标记供终端态红条）
    if (lo.errKind === 'GATEWAY_AUTH_PLACEHOLDER_DENIED' || lo.errKind === 'GATEWAY_AUTH_FAILED') {
      this.showReissueCard = true;
      try {
        const p = this.prefs();
        p.putSync('gw.tokenInvalid', true);
        p.flush();
      } catch (e) {
      }
    } else if (lo.errKind === 'GATEWAY_OTP_REQUIRED') {
      this.otpHighlight = true;
      try {
        const p = this.prefs();
        p.putSync('gw.otpRequired', true);
        p.flush();
      } catch (e) {
      }
    }
    return false;
  }

  private async testConn(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.result = '…正在登录网关';
    try {
      await this.ensureLogin();
    } finally {
      this.busy = false;
    }
  }

  private async loadResources(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.result = '…登录并拉取资源列表';
    try {
      const ok = await this.ensureLogin();
      if (!ok) {
        this.resources = [];
        return;
      }
      const list = await GatewayApi.listResources(this.base, this.resultJwt);
      this.resources = list;
      if (list.length === 0) {
        this.result = '✔ 登录成功，但网关未返回任何资源';
      } else {
        this.result = `✔ 登录成功，共 ${list.length} 个资源，点击选用`;
      }
    } catch (e) {
      this.resources = [];
      this.result = `✘ ${(e as Error).message}`;
    } finally {
      this.busy = false;
    }
  }

  /** R-20261202：进程内读剪贴板填 Token——绕开软键盘/注入丢字（宿主 Set-Clipboard 同步链路实测可用） */
  private async pasteToken(): Promise<void> {
    try {
      const pb = pasteboard.getSystemPasteboard();
      const data = await pb.getData();
      const txt = data.getPrimaryText();
      if (txt !== undefined && txt !== null && txt.trim().length > 0) {
        this.token = txt.trim();
        this.result = `✔ 已从剪贴板填入 Token（${this.token.length} 字符）`;
        // 换了新 token：清除失效引导卡（新凭据待测试验证）
        this.clearGatewayFlags();
      } else {
        this.result = '✘ 剪贴板为空或非文本';
      }
    } catch (e) {
      this.result = `✘ 读剪贴板失败: ${(e as Error).message}`;
    }
  }

  private save(): void {
    if (this.resourceId.trim().length === 0) {
      this.result = '✘ 请填写资源 ID（gw-admin 签发结果中的 resource_id）';
      return;
    }
    if (this.authType === 'token' && this.token.trim().length === 0) {
      this.result = '✘ 请填写 Token（gw-admin 签发）';
      return;
    }
    if (this.authType === 'userpass' && this.username.trim().length === 0) {
      this.result = '✘ 请填写用户名';
      return;
    }
    const p = this.prefs();
    p.putSync('gw.base', this.base.trim());
    p.putSync('gw.auth', this.authType);
    p.putSync('gw.token', this.token.trim());
    p.putSync('gw.username', this.username.trim());
    p.putSync('gw.password', this.password);
    p.putSync('gw.resourceId', this.resourceId.trim());
    p.putSync('gw.otp', this.otp.trim());
    p.putSync('gw.configured', true);
    p.flush();
    this.clearGatewayFlags();
    this.configured = true;
  }

  private pickResource(r: ResourceItem): void {
    this.resourceId = r.id;
    this.result = `已选资源：${r.id}`;
  }

  @Builder
  fieldLabel(text: string) {
    Text(text).fontSize(13).fontColor('#8aa0b4').margin({ top: 14, bottom: 6 });
  }

  @Builder
  titleBlock() {
    Text('EasySSH · 网关配置')
      .fontSize(22).fontWeight(FontWeight.Bold).fontColor('#e6eef5')
      .margin({ top: this.showReissueCard ? 12 : 24, bottom: 4 }).width('100%');
    Text('壳内终端经 easyssh.cn 网关 WSS 隧道连接 SSH 资源；凭据在官网服务台 gw-admin 自助签发')
      .fontSize(12).fontColor('#8aa0b4').width('100%').margin({ bottom: 8 });
  }

  /** 左列（横屏）：网关地址 + 认证方式 + 凭据区；竖屏时与右列顺序堆叠 */
  @Builder
  formLeft() {
    this.fieldLabel('网关地址')
    TextInput({ text: this.base, placeholder: 'https://easyssh.cn' })
      .onChange((v: string) => { this.base = v; })
      .backgroundColor('#101922').borderColor('#22303d').fontColor('#e6eef5');

    this.fieldLabel('认证方式')
    Row({ space: 8 }) {
      Button('Token (JWT)（生产推荐）')
        .fontSize(13)
        .backgroundColor(this.authType === 'token' ? '#34d399' : '#101922')
        .fontColor(this.authType === 'token' ? '#06120b' : '#8aa0b4')
        .onClick(() => { this.authType = 'token'; })
        .layoutWeight(1);
      Button('账号密码（仅 dev 网关）')
        .fontSize(13)
        .backgroundColor(this.authType === 'userpass' ? '#34d399' : '#101922')
        .fontColor(this.authType === 'userpass' ? '#06120b' : '#8aa0b4')
        .onClick(() => { this.authType = 'userpass'; })
        .layoutWeight(1);
    }

    if (this.authType === 'token') {
      this.fieldLabel('Token（gw-admin「签发 token」结果）')
      TextArea({ text: this.token, placeholder: '粘贴签发的 Token (JWT)' })
        .onChange((v: string) => { this.token = v; })
        .backgroundColor('#101922').borderColor('#22303d').fontColor('#e6eef5')
        .height(76);
      Button('从剪贴板粘贴 Token')
        .fontSize(13)
        .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
        .fontColor('#34d399')
        .width('100%').margin({ top: 6 })
        .onClick(() => { this.pasteToken(); });
      // 2.1b：有效期口径说明（对齐 auth.rs：长期 token 登录时校验 → 重签 600s 短期会话 JWT）
      Text('Token 有效期以 gw-admin 签发时选择为准（支持 10 分钟～30 天）；长期 Token 保存后 App 每次连接自动换取 600s 短期会话，无需重复填写')
        .fontSize(11).fontColor('#5f7382').width('100%').margin({ top: 6 });
    } else {
      this.fieldLabel('用户名')
      TextInput({ text: this.username, placeholder: '仅 dev_mode 网关放行' })
        .onChange((v: string) => { this.username = v; })
        .backgroundColor('#101922').borderColor('#22303d').fontColor('#e6eef5');
      this.fieldLabel('密码')
      TextInput({ text: this.password, placeholder: '可选' })
        .type(InputType.Password)
        .onChange((v: string) => { this.password = v; })
        .backgroundColor('#101922').borderColor('#22303d').fontColor('#e6eef5');
      // R-20261202：OTP 仅 userpass 路径校验（auth.rs token 直登不消费 OTP），token 模式隐藏该栏
      this.fieldLabel('OTP 动态码（可选，dev 网关开启二次认证时必填）')
      TextInput({ text: this.otp, placeholder: '6 位动态码' })
        .type(InputType.Number)
        .onChange((v: string) => {
          this.otp = v;
          if (v.length > 0) {
            this.otpHighlight = false;
          }
        })
        .backgroundColor(this.otpHighlight ? '#2a1414' : '#101922')
        .borderColor(this.otpHighlight ? '#f87171' : '#22303d')
        .fontColor('#e6eef5');
      if (this.otpHighlight) {
        Text('网关要求 OTP 二次认证：请填写 6 位动态码后重试')
          .fontSize(11).fontColor('#f87171').width('100%').margin({ top: 4 });
      }
    }
  }

  /** 右列（横屏）：资源 ID + 列表 + 操作按钮 + 结果；竖屏时与左列顺序堆叠 */
  @Builder
  formRight() {
    this.fieldLabel('资源 ID（resource_id）')
    Row({ space: 8 }) {
      TextInput({ text: this.resourceId, placeholder: '如 ssh-jump01' })
        .onChange((v: string) => { this.resourceId = v; })
        .backgroundColor('#101922').borderColor('#22303d').fontColor('#e6eef5')
        .layoutWeight(1);
      Button('获取列表')
        .fontSize(13)
        .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
        .fontColor('#34d399')
        .enabled(!this.busy)
        .onClick(() => {
          this.loadResources();
        });
    }

    if (this.resources.length > 0) {
      Column() {
        ForEach(this.resources, (r: ResourceItem) => {
          Row() {
            Text(r.id).fontSize(14).fontColor('#34d399').fontWeight(FontWeight.Medium);
            Blank();
            Text(r.name).fontSize(12).fontColor('#8aa0b4');
          }
          .width('100%').padding({ top: 8, bottom: 8, left: 10, right: 10 })
          .borderRadius(6).backgroundColor(this.resourceId === r.id ? '#12241c' : '#101922')
          .onClick(() => { this.pickResource(r); });
        }, (r: ResourceItem) => r.id)
      }
      .width('100%').margin({ top: 6 })
      .border({ width: 1, color: '#22303d', radius: 8 });
    }

    Row({ space: 10 }) {
      Button('测试连接')
        .fontSize(15)
        .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
        .fontColor('#e6eef5')
        .enabled(!this.busy)
        .onClick(() => { this.testConn(); })
        .layoutWeight(1);
      Button('保存并进入终端')
        .fontSize(15).fontWeight(FontWeight.Medium)
        .backgroundColor('#34d399').fontColor('#06120b')
        .enabled(!this.busy)
        .onClick(() => { this.save(); })
        .layoutWeight(1);
    }
    .width('100%').margin({ top: 22, bottom: 8 });

    if (this.result.length > 0) {
      Text(this.result)
        .fontSize(12).fontColor(this.result.startsWith('✔') ? '#34d399' : '#f87171')
        .width('100%').margin({ top: 8 });
    }

    Text('说明：网关 TLS 由系统证书库校验（easyssh.cn 为有效证书）；自签名网关请在网关侧配置有效证书。')
      .fontSize(11).fontColor('#5f7382').width('100%').margin({ top: 18, bottom: 30 });
  }

  build() {
    Scroll() {
      Column() {
        // ---- 2.1：重新签发引导卡（token 失效时置顶） ----
        if (this.showReissueCard) {
          Column({ space: 6 }) {
            Text('⚠ Token 已过期或无效')
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor('#f87171');
            Text('当前保存的长期 Token 已被网关拒绝（无效或已过期）。请打开 gw-admin 重新签发，粘贴新 Token 后点「测试连接」确认。')
              .fontSize(12).fontColor('#c8d6e2');
            Row({ space: 8 }) {
              Button('打开 gw-admin 重新签发')
                .fontSize(13).height(32).layoutWeight(1)
                .backgroundColor('#2a1414').borderColor('#f87171').borderWidth(1)
                .fontColor('#f87171')
                .onClick(() => { this.openGwAdmin(); });
              Button('知道了')
                .fontSize(13).height(32)
                .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
                .fontColor('#8aa0b4')
                .onClick(() => { this.clearGatewayFlags(); });
            }
          }
          .width('100%')
          .padding(12)
          .margin({ top: 18 })
          .borderRadius(8)
          .border({ width: 1, color: '#f87171' })
          .backgroundColor('#1a1013')
          .alignItems(HorizontalAlign.Start)
        }

        // ---- 断点布局：≥600vp 两列网格（Row 双 Column layoutWeight(1)）；<600vp 单列堆叠 ----
        if (this.isWide) {
          Row({ space: 18 }) {
            Column() {
              this.titleBlock()
              this.formLeft()
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Column() {
              this.formRight()
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        } else {
          Column() {
            this.titleBlock()
            this.formLeft()
            this.formRight()
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .constraintSize({ minWidth: '100%' })
        }
      }
      .padding({ left: 18, right: 18 })
      .width('100%').alignItems(HorizontalAlign.Start)
      .constraintSize({ minWidth: '100%' })
    }
    .width('100%').height('100%')
    .backgroundColor('#0a0f14')
    .scrollBar(BarState.Auto)
    .align(Alignment.Top);
  }
}
