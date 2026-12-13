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
import { t } from '../common/i18n';
import { HostList, HostRecord, newTemplate } from './HostList';
import { HostEdit } from './HostEdit';
import { Lock } from './Lock';
import { SftpBrowsePage } from './SftpBrowse';
import { TransferQueuePage } from './TransferQueue';
import { ToolsPage } from './Tools';
import { MePage } from './Me';

const PREF_NAME: string = 'gateway_cfg';
const TAG: string = 'easyssh-index';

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
