/* §5.5 统一文本组件 EText：maxLines / ellipsis / tabular figures 内建。
 *
 * 设计硬性要求（mobile-ui-design.md §5.5 工程机制 4）：
 * 「组件层统一封装：ArkTS EText（maxLines/ellipsis/tabular 内建），
 *   禁止业务代码裸用 Text 不设 maxLines」。
 *
 * 双 API 兼容（壳层 worker 约定）：
 * - 本组件（TabNav/HostList/HostEdit/Lock）使用 content / lines；
 * - 工具页 / 传输页 worker 使用 text / maxLines；
 *   解析优先级：text 非空 > content；maxLines > 0 > lines。
 *
 * 默认行为：
 * - 单行，超出 ellipsis（列表卡片/按钮/Tab 标签天然兼容 en/ko 超长文案）；
 * - tabular=true 时启用 OpenType 'tnum'（延迟/端口等数字列四语不跳动）；
 * - color 缺省取 AppTheme.c('text-primary')；fullWidth=false 时不撑满父容器，
 *   供分组胶囊/徽章等「内容撑开宽度」场景（§5.5 分组胶囊规则）。
 * 结构说明：build 根必须唯一且 if/else 不能当根（ArkUI 渲染控制规则，
 * 条件语句须在容器内），故以 Stack 为容器根、内部条件渲染两种 Text 形态。
 */

import { AppTheme } from './Theme';

@Component
export struct EText {
  /** 文本内容（content 与 text 双名兼容，text 优先） */
  content: string = '';
  text: string = '';
  /** 行数（lines 与 maxLines 双名兼容，maxLines>0 优先） */
  lines: number = 1;
  maxLines: number = 0;
  tabular: boolean = false;
  fsize: number = 14;
  color: string = '';
  weight: FontWeight = FontWeight.Normal;
  falign: TextAlign = TextAlign.Start;
  /** false = 宽度由内容撑开（胶囊/徽章场景） */
  fullWidth: boolean = true;

  private resolvedContent(): string {
    return this.text.length > 0 ? this.text : this.content;
  }

  private resolvedLines(): number {
    return this.maxLines > 0 ? this.maxLines : this.lines;
  }

  private resolvedColor(): string {
    return this.color.length > 0 ? this.color : AppTheme.c('text-primary');
  }

  build() {
    // it-s1 重构：原 Stack 根 + 内部 if/else 双 Text 形态，在「无显式宽父容器/作为 Row
    // 直接子节点」时 Stack wrap 测量把 Text 的 100% 解析为整行可用宽，导致 layoutWeight
    // 兄弟节点被挤成 0 宽整节点移除（真机 dump 实证：Me navRow 的 Column 被移除、
    // '›' 占满整行）。改为纯 Text 根：fullWidth 用 constraintSize.minWidth 表达
    // （minWidth '100%' 视觉等效 width('100%') 且允许内容测量；false 时 wrap 内容）。
    Text(this.resolvedContent())
      .fontSize(this.fsize)
      .fontColor(this.resolvedColor())
      .fontWeight(this.weight)
      .textAlign(this.falign)
      .maxLines(this.resolvedLines())
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .fontFeature(this.tabular ? 'tnum on' : 'normal')
      .constraintSize({ minWidth: this.fullWidth ? '100%' : 0 })
  }
}
