/* T1 rawfile Web 层语言注入桥（javaScriptProxy 同步对象）。
 *
 * nterm/index.html（TerminalPage H2 页）与 terminal/index.html（Index H1 页）的
 * IIFE 在脚本执行期同步调用 window.uilang.getLang() 选择页内词典（zh/en/ko，
 * 与桌面端 zh-CN/zh-TW/en/ko 口径对齐）。
 * i18n-quad 四语：ArkTS 侧已扩为 zh/tw/en/ko 四段；rawfile 页内词典暂为三段，
 * 故 'tw' 在本桥映射为 'zh' 简体回退（繁体用户读简体词典无碍，避免未知语言
 * 回退 en 的劣化）。页内仍保留 location.search 的 ?lang= 解析（loadUrl 场景优先）。
 * 纯只读对象，不触碰 GatewayBridge / NTermBridge 数据面。
 */
import { getLang } from './i18n';

export class UiLangProxy {
  getLang(): string {
    const l = getLang();
    // rawfile Web 层词典无 TW 段：真繁体映射回 zh 简体段（Web 层后续扩 TW 段后移除映射）
    return l === 'tw' ? 'zh' : l;
  }
}
