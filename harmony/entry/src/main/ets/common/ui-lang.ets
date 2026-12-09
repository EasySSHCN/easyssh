/* T1 rawfile Web 层语言注入桥（javaScriptProxy 同步对象）。
 *
 * nterm/index.html（TerminalPage H2 页）与 terminal/index.html（Index H1 页）的
 * IIFE 在脚本执行期同步调用 window.uilang.getLang() 选择页内三语言词典（zh/en/ko，
 * 与桌面端 zh-CN/zh-TW/en/ko 口径对齐，zh 兼作繁体回退）。
 * 为什么不用 URL 参数：Web 组件 src 用 $rawfile(...)（Resource 类型）无法拼接
 * `?lang=` query；javaScriptProxy 在页面脚本执行前注入，同步取语言是等效且可靠的
 * 参数传递通道。页内仍保留 location.search 的 ?lang= 解析（loadUrl 场景优先）。
 * 纯只读对象，不触碰 GatewayBridge / NTermBridge 数据面。
 */
import { getLang } from './i18n';

export class UiLangProxy {
  getLang(): string {
    return getLang();
  }
}
