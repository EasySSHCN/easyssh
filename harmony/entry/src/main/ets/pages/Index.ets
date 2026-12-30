/* 主页壳（集成版）：TabNav 4 Tab（主机 / 传输 / 工具 / 我的）+ 启动锁门 + HostEdit 全屏层。
 *
 * 导航骨架（§4.1）：底部 4 Tab 常驻（56vp + 底部安全区避让），标签单行 10sp ellipsis
 * （§5.5 Tab 规则）；连接后 TerminalPage 全屏压在 Tab 之上（router 页面栈，§4.1）。
 * - 主机 Tab → HostList（会话卡片列表 + 数据层）
 * - 传输 Tab → SftpBrowsePage（双面板 SFTP 浏览；onOpenQueue → Tab 内切换 TransferQueuePage）
 * - 工具 Tab → ToolsPage（端口转发 / SPA / 宏 / 广播 / 延迟监控）
 * - 我的 Tab → MePage（完整设置页：安全 / 网关 / SPA / 同步 / 外观与语言 / 关于）
 * 语言切换（§集成）：MePage setLang → AppStorage('ui.lang') 广播 → 本页 langRev++
 * → tabBody 奇偶分支销毁重建，嵌入页文案即时换语；router 独立页下次进入生效。
 * 启动锁（§6.7）：冷启与回前台触发由 EntryAbility 写 AppStorage 'lock.relock' +
 * 本页读 lock.enabled 门控，Lock 组件全屏覆盖，解锁后进 TabNav。
 *
 * 旧网关 POC 双态壳（TerminalScreen/ConfigPage 内嵌流程）由 TerminalPage 承接，
 * 本页不再内嵌 Web 终端；term/poc 启动参数透传链路在 EntryAbility 保持原样。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { window, display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { EText } from '../common/EText';
import { AppTheme } from '../common/Theme';
import { getSecure } from '../common/securestore';
import { t, tf } from '../common/i18n';
import bridgeMod from 'libeasyssh_napi.so';
import {
  OTA_AUTO_DELAY_MS, OTA_DOWNLOAD_PAGE, OTA_MANIFEST_DEFAULT, OTA_PREF_NAME,
  otaGetApiVersion, otaGetAutoPolicy, otaGetChannel, otaGetCurrentVersion,
  otaGetInstallId, otaGetLastCheckAt, otaIsAutoDue, otaIsRetryableError,
  otaSetLastCheckAt, otaSleep, otaTruncateNotes
} from '../common/otaAuto';
import { HostList, HostRecord, newTemplate } from './HostList';
import { HostEdit } from './HostEdit';
import { Lock } from './Lock';
import { SftpBrowsePage } from './SftpBrowse';
import { TransferQueuePage } from './TransferQueue';
import { ToolsPage } from './Tools';
import { MePage } from './Me';

const PREF_NAME: string = 'gateway_cfg';
const TAG: string = 'easyssh-index';

/** 自动检查返回的 mobile 清单 JSON（仅取弹窗/判断所需字段） */
interface OtaAutoInfo {
  signatureVerified?: boolean;
  updateAvailable?: boolean;
  rolloutExcluded?: boolean;
  version?: string;
  versionCode?: number;
  notes?: string;
  publishedAt?: string;
  size?: number;
}

@Entry
@Component
struct Index {
  @State ready: boolean = false;
  @State locked: boolean = false;
  @State curTab: number = 0; // 0 主机 | 1 传输 | 2 工具 | 3 我的
  @State queueView: boolean = false; // 传输 Tab 子视图：false=SFTP 浏览 | true=队列页
  @State editOpen: boolean = false;
  @State editTarget: HostRecord = newTemplate();
  @State bottomInset: number = 0;
  // 语言切换即时刷新：setLang 广播 AppStorage('ui.lang') → langRev++ → build 内
  // 奇偶分支切换强制销毁重建 Tab 子树（嵌入的 HostList/Sftp/Tools/Me 全部重取 t() 文案）
  @StorageProp('ui.lang') @Watch('onLangChanged') uiLang: string = '';
  @State langRev: number = 0;
  // hm-int 集成：TerminalPage 会话抽屉"新建会话"广播 nav.tabReq（时间戳事件键）→ 切主机 Tab
  @StorageProp('nav.tabReq') @Watch('onNavTabReq') navTabReq: number = 0;
  @StorageProp('appThemeMode') themeMode: number = 0;
  @StorageProp('lock.relock') @Watch('onRelock') relockFlag: string = '0';
  private ctx: common.UIAbilityContext | null = null;
  // OTA 启动自动检查：仅冷启调度一次；页面销毁清理定时器
  private otaAutoScheduled: boolean = false;
  private otaAutoRunning: boolean = false;
  // 10s 到期时仍锁屏（或检查中途上锁）：保留 pending，解锁回调后按 policy 立即补一次到期检查
  private otaAutoPending: boolean = false;
  private otaDestroyed: boolean = false;
  private otaTimer: number = -1;

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.UIAbilityContext;
    if (this.ctx === null) {
      this.ready = true;
      return;
    }
    // 启动锁冷启门（EntryAbility 回前台重锁走 'lock.relock' 通道，此处兜底读一次）
    try {
      const p = preferences.getPreferencesSync(this.ctx, { name: PREF_NAME });
      const lockOn = p.getSync('lock.enabled', false) as boolean;
      const hasPin = getSecure(this.ctx, 'lock.pin.wrap').length > 0 || getSecure(this.ctx, 'lock.pin').length > 0;
      this.locked = lockOn && hasPin;
    } catch (e) {
      this.locked = false;
    }
    if (AppStorage.get<string>('lock.relock') === '1') {
      this.locked = true;
      AppStorage.setOrCreate('lock.relock', '0');
    }
    this.readBottomInset();
    this.ready = true;
    this.scheduleOtaAutoCheck();
  }

  aboutToDisappear(): void {
    this.otaDestroyed = true;
    if (this.otaTimer >= 0) {
      clearTimeout(this.otaTimer);
      this.otaTimer = -1;
    }
  }

  /** 启动后延迟 10s 自动检查 OTA（仅冷启一次；锁屏/销毁时不检查/不弹窗） */
  private scheduleOtaAutoCheck(): void {
    if (this.otaAutoScheduled || this.ctx === null) {
      return;
    }
    this.otaAutoScheduled = true;
    this.otaTimer = setTimeout(() => {
      this.otaTimer = -1;
      if (this.otaDestroyed) {
        return;
      }
      if (this.locked) {
        // 10s 到期仍锁屏：不绕过启动锁；保留 pending，由 Lock.onUnlocked 解锁后立即补查
        this.otaAutoPending = true;
        return;
      }
      this.runOtaAutoCheck();
    }, OTA_AUTO_DELAY_MS);
  }

  /**
   * 自动检查主流程：
   * - 频率：startup 每次启动；daily 距上次≥24h；weekly≥7d；off 跳过；从未检查/时钟回拨视为到期；
   * - 参数与 Me 手动检查同源（共享 common/otaAuto.ets）：固定官方源、me.ota.* 偏好、installId、channel、apiVersion；
   * - 仅 `OTA_NET|` 错误重试（最多 3 次，1s/2s 退避）；SIG/FORMAT/VERSION/ARG 等永久错误不重试；
   * - lastCheckAt 仅在成功检查（RPC 返回且 JSON 解析成功）后写入，失败不写；
   * - 发现更新且未锁屏时 AlertDialog 提示，主按钮跳官网下载页（系统确认侧载）。
   */
  private async runOtaAutoCheck(): Promise<void> {
    const ctx = this.ctx;
    if (ctx === null || this.otaAutoRunning || this.otaDestroyed) {
      return;
    }
    if (this.locked) {
      this.otaAutoPending = true; // 未解锁不执行；解锁后由 onUnlocked 补查
      return;
    }
    let prefs: preferences.Preferences;
    try {
      prefs = preferences.getPreferencesSync(ctx, { name: OTA_PREF_NAME });
    } catch (e) {
      hilog.warn(0, TAG, 'ota prefs fail: %{public}s', (e as Error).message);
      return;
    }
    const policy = otaGetAutoPolicy(prefs);
    if (!otaIsAutoDue(policy, otaGetLastCheckAt(prefs), Date.now())) {
      return;
    }
    this.otaAutoRunning = true;
    try {
      const installId = otaGetInstallId(prefs);
      if (installId.length === 0) {
        return;
      }
      const channel = otaGetChannel(prefs);
      const api = otaGetApiVersion();
      const ver = otaGetCurrentVersion();
      const curVer: string | undefined = ver.version.length > 0 ? ver.version : undefined;
      const curCode: number | undefined = ver.code > 0 ? ver.code : undefined;
      const backoffMs: number[] = [0, 1000, 2000];
      let lastErr = '';
      for (let attempt = 0; attempt < 3; attempt++) {
        if (attempt > 0) {
          await otaSleep(backoffMs[attempt]);
        }
        if (this.otaDestroyed) {
          return;
        }
        if (this.locked) {
          this.otaAutoPending = true; // 中途上锁：停止重试，解锁后再按 policy 判定
          return;
        }
        try {
          const raw: string = await bridgeMod.otaCheckMobile(
            OTA_MANIFEST_DEFAULT, curVer, curCode, installId, channel, api);
          const info = JSON.parse(raw) as OtaAutoInfo;
          // 写 lastCheckAt 前再次校验验签标记：仅 signatureVerified===true 才算成功检查
          if (info.signatureVerified !== true) {
            hilog.warn(0, TAG, 'ota auto check response not signatureVerified; skip lastCheckAt');
            return; // 不写时间、不弹窗、不重试
          }
          // 成功检查后才写 lastCheckAt（含已是最新/灰度未命中/发现更新）
          otaSetLastCheckAt(prefs, Date.now());
          if (info.updateAvailable === true) {
            if (this.locked) {
              this.otaAutoPending = true; // 已上锁不弹窗；解锁后按 policy 再判定
            } else if (!this.otaDestroyed) {
              this.showAutoUpdateDialog(info);
            }
          }
          return;
        } catch (e) {
          const msg = `${(e as Error).message}`;
          lastErr = msg;
          if (!otaIsRetryableError(msg)) {
            return; // 永久错误（SIG/FORMAT/VERSION/ARG 等）不重试、不写 lastCheckAt
          }
        }
      }
      hilog.warn(0, TAG, 'ota auto check failed after 3 attempts: %{public}s', lastErr);
    } catch (e) {
      hilog.warn(0, TAG, 'ota auto check error: %{public}s', (e as Error).message);
    } finally {
      this.otaAutoRunning = false;
    }
  }

  /** 自动检查发现新版本：AlertDialog（标题/截断 notes/稍后 + 前往下载）；不展示命令行安装指引 */
  private showAutoUpdateDialog(info: OtaAutoInfo): void {
    const ver = info.version ? info.version : '';
    const rawNotes = info.notes ? info.notes : '';
    const notes = otaTruncateNotes(rawNotes, 400);
    const ctx = this.ctx;
    try {
      AlertDialog.show({
        title: tf('mobile.me.otaNewVersionTitle', [ver]),
        message: notes.length > 0 ? notes : t('mobile.me.otaNotesLabel'),
        primaryButton: {
          value: t('mobile.me.otaGoDownload'),
          action: () => {
            // 重新上锁/页面销毁后不再响应（AlertDialog.show 无可靠关闭句柄，详见文档限制说明）
            if (this.locked || this.otaDestroyed) {
              return;
            }
            if (ctx !== null) {
              ctx.openLink(OTA_DOWNLOAD_PAGE).catch(() => {
              });
            }
          }
        },
        secondaryButton: {
          value: t('mobile.me.otaLater'),
          action: () => {
          }
        }
      });
    } catch (e) {
      hilog.warn(0, TAG, 'ota dialog failed: %{public}s', (e as Error).message);
    }
  }

  /** EntryAbility 回前台置位 'lock.relock' → 重新上锁 */
  private onRelock(): void {
    if (AppStorage.get<string>('lock.relock') === '1') {
      this.locked = true;
      AppStorage.setOrCreate('lock.relock', '0');
    }
  }

  /** i18n setLang 广播 → langRev++ → Tab 子树销毁重建（语言切换即生效） */
  private onLangChanged(): void {
    this.langRev += 1;
  }

  /** TerminalPage onCreateSession 广播 nav.tabReq → 切主机 Tab（简化语义：跳回主机列表） */
  private onNavTabReq(): void {
    if (this.navTabReq > 0) {
      this.curTab = 0;
      this.queueView = false;
    }
  }

  /** 底部导航条避让高度（TYPE_NAVIGATION_INDICATOR，px→vp） */
  private readBottomInset(): void {
    if (this.ctx === null) {
      return;
    }
    try {
      const density = display.getDefaultDisplaySync().densityPixels;
      if (!(density > 0)) {
        return;
      }
      window.getLastWindow(this.ctx).then((w: window.Window) => {
        try {
          const area = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
          this.bottomInset = area.bottomRect.height / density;
        } catch (e) {
        }
      }).catch(() => {
      });
    } catch (e) {
      hilog.warn(0, TAG, 'bottom inset read failed: %{public}s', (e as Error).message);
    }
  }

  /* ---------- Tab 内容（集成版：传输=SftpBrowse/队列、工具=ToolsPage、我的=MePage） ---------- */

  /** 传输 Tab：浏览 ↔ 队列子视图（SftpBrowsePage onOpenQueue → 队列页，‹ 返回浏览） */
  @Builder
  transferTab() {
    if (this.queueView) {
      TransferQueuePage({
        onClose: (): void => {
          this.queueView = false;
        }
      })
    } else {
      SftpBrowsePage({
        onOpenQueue: (): void => {
          this.queueView = true;
        }
      })
    }
  }

  /** Tab 内容区 + 底部导航（宿主级；语言切换经 langRev 奇偶分支整体销毁重建）
   *  it-s1 修复：真机 dump 显示 tabItem Column origBounds 高 182px 被可视区裁到 91px——
   *  页面区未用 layoutWeight(1) 压缩，TabNav 被推到屏幕底缘之外导致标签全被裁掉。
   *  修复 = 页面包进 layoutWeight(1) 子 Column，TabNav 固定驻留底部。 */
  @Builder
  tabBody() {
    Column() {
      Column() {
        if (this.curTab === 0) {
          HostList({
            onEdit: (rec: HostRecord) => {
              this.editTarget = rec;
              this.editOpen = true;
            }
          })
        } else if (this.curTab === 1) {
          this.transferTab()
        } else if (this.curTab === 2) {
          ToolsPage()
        } else {
          MePage()
        }
      }
      .width('100%')
      .layoutWeight(1)

      // ---- 底部 TabNav：56vp + 安全区避让（§5.3） ----
      Row() {
        this.tabItem(0, '🖥', 'mobile.tab.hosts')
        this.tabItem(1, '📂', 'mobile.tab.transfer')
        this.tabItem(2, '🔧', 'mobile.tab.tools')
        this.tabItem(3, '👤', 'mobile.tab.me')
      }
      .width('100%')
      .padding({ bottom: this.bottomInset })
      .backgroundColor(AppTheme.c('bg-secondary'))
      .border({ width: { top: 1 }, color: AppTheme.c('bg-elevated') })
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  tabItem(idx: number, glyph: string, labelKey: string) {
    Column({ space: 2 }) {
      Text(glyph)
        .fontSize(20)
        .fontColor(this.curTab === idx ? AppTheme.c('accent') : AppTheme.c('text-muted'))
      // it-s1 修复：标签由 EText 换裸 Text——真机 dump 显示 EText 在此容器整节点塌陷
      //（Tab Column 高度塌为 91px=仅图标），且异常横条即塌陷 EText 的残余渲染
      Text(t(labelKey))
        .fontSize(10)
        .fontColor(this.curTab === idx ? AppTheme.c('accent') : AppTheme.c('text-muted'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center)
        .width('100%')
    }
    .layoutWeight(1)
    .height(AppTheme.n('tab-h'))
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.curTab = idx;
    })
  }

  build() {
    Stack() {
      if (!this.ready) {
        Column() {
          Text('EasySSH')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.c('accent'))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(AppTheme.c('bg-primary'))
      } else {
        Column() {
          // ---- Tab 内容区（langRev 奇偶双分支：切换即销毁重建子树，嵌入页文案即时换语） ----
          if (this.langRev % 2 === 0) {
            this.tabBody()
          } else {
            this.tabBody()
          }
        }
        .width('100%')
        .height('100%')
        .backgroundColor(AppTheme.c('bg-primary'))

        // ---- HostEdit 全屏层（新建/编辑连接） ----
        if (this.editOpen) {
          HostEdit({
            rec: this.editTarget,
            onClose: () => {
              this.editOpen = false;
            },
            onSaved: () => {
              this.editOpen = false;
            }
          })
        }

        // ---- 启动锁全屏层（冷启/回前台触发） ----
        if (this.locked) {
          Lock({
            onUnlocked: () => {
              this.locked = false;
              // 10s 到期时仍锁屏（或检查中途上锁）的 pending 检查：解锁后立即按 policy 补一次
              if (this.otaAutoPending && !this.otaDestroyed) {
                this.otaAutoPending = false;
                this.runOtaAutoCheck();
              }
            }
          })
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.c('bg-primary'))
  }
}
