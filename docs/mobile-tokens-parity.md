# 手机端 Design Tokens 三向一致性报告

> 生成工具：`tools/gen-mobile-tokens.mjs`（只读解析，不改任何源文件）
> 生成日期：2026-12-11
> 三方：**方案规范** `docs/mobile-ui-design.md` §5.2/§5.3 · **鸿蒙实现** `harmony/entry/src/main/ets/common/Theme.ets` · **安卓实现** `android/app/src/main/java/cn/easyssh/app/ui/Theme.kt`

## 0. 比对口径

- 色值统一归一成 8 位 ARGB 再比：`rgba(52,211,153,.55)` → `#8C34D399`；6 位 `#RRGGBB` 视为 alpha=FF。方案写 rgba、实现写 ARGB **不算不一致**。
- 尺寸（vp/dp）与动效（ms）按数值比。
- verdict：`一致` / `不一致` / `缺失`（某一方没有该 token）。门禁只判 `不一致`；`缺失` 记 WARN（多为文档漏项）。

## 1. 汇总

| 项 | 数量 |
|---|---|
| 比对条目 | 41（色 30 + 尺寸 8 + 动效 3） |
| 一致 | 41 |
| 不一致 | 0 |
| 缺失 | 0 |
| 六色标签盘 | 一致 |
| 平台扩展 token | 安卓 9 个 |
| 判定 | **PASS（三向一致）** |

## 2. 逐 token 比对

| 类别 | token | spec | harmony | android | verdict |
|---|---|---|---|---|---|
| color/dark | `accent` | #FF10B981 | #FF10B981 | #FF10B981 | 一致 |
| color/dark | `accent-strong` | #FF059669 | #FF059669 | #FF059669 | 一致 |
| color/dark | `accent-text` | #FF34D399 | #FF34D399 | #FF34D399 | 一致 |
| color/dark | `bg-elevated` | #FF1E293B | #FF1E293B | #FF1E293B | 一致 |
| color/dark | `bg-primary` | #FF0B1120 | #FF0B1120 | #FF0B1120 | 一致 |
| color/dark | `bg-secondary` | #FF0F172A | #FF0F172A | #FF0F172A | 一致 |
| color/dark | `danger` | #FFF87171 | #FFF87171 | #FFF87171 | 一致 |
| color/dark | `focus-ring` | #8C34D399 | #8C34D399 | #8C34D399 | 一致 |
| color/dark | `info` | #FF60A5FA | #FF60A5FA | #FF60A5FA | 一致 |
| color/dark | `success` | #FF34D399 | #FF34D399 | #FF34D399 | 一致 |
| color/dark | `term-bg` | #FF0B1120 | #FF0B1120 | #FF0B1120 | 一致 |
| color/dark | `text-muted` | #FF64748B | #FF64748B | #FF64748B | 一致 |
| color/dark | `text-primary` | #FFE2E8F0 | #FFE2E8F0 | #FFE2E8F0 | 一致 |
| color/dark | `text-secondary` | #FF94A3B8 | #FF94A3B8 | #FF94A3B8 | 一致 |
| color/dark | `warning` | #FFFBBF24 | #FFFBBF24 | #FFFBBF24 | 一致 |
| color/light | `accent` | #FF059669 | #FF059669 | #FF059669 | 一致 |
| color/light | `accent-strong` | #FF059669 | #FF059669 | #FF059669 | 一致 |
| color/light | `accent-text` | #FF047857 | #FF047857 | #FF047857 | 一致 |
| color/light | `bg-elevated` | #FFFFFFFF | #FFFFFFFF | #FFFFFFFF | 一致 |
| color/light | `bg-primary` | #FFF8FAFC | #FFF8FAFC | #FFF8FAFC | 一致 |
| color/light | `bg-secondary` | #FFF1F5F9 | #FFF1F5F9 | #FFF1F5F9 | 一致 |
| color/light | `danger` | #FFDC2626 | #FFDC2626 | #FFDC2626 | 一致 |
| color/light | `focus-ring` | #73059669 | #73059669 | #73059669 | 一致 |
| color/light | `info` | #FF2563EB | #FF2563EB | #FF2563EB | 一致 |
| color/light | `success` | #FF059669 | #FF059669 | #FF059669 | 一致 |
| color/light | `term-bg` | #FF0F172A | #FF0F172A | #FF0F172A | 一致 |
| color/light | `text-muted` | #FF94A3B8 | #FF94A3B8 | #FF94A3B8 | 一致 |
| color/light | `text-primary` | #FF0F172A | #FF0F172A | #FF0F172A | 一致 |
| color/light | `text-secondary` | #FF475569 | #FF475569 | #FF475569 | 一致 |
| color/light | `warning` | #FFB45309 | #FFB45309 | #FFB45309 | 一致 |
| size | `btn-primary-h` | 48 | 48 | 48 | 一致 |
| size | `btn-radius` | 10 | 10 | 10 | 一致 |
| size | `card-min-h` | 64 | 64 | 64 | 一致 |
| size | `card-radius` | 12 | 12 | 12 | 一致 |
| size | `pill-radius` | 999 | 999 | 999 | 一致 |
| size | `tab-h` | 56 | 56 | 56 | 一致 |
| size | `tag-bar-w` | 3 | 3 | 3 | 一致 |
| size | `target-min` | 44 | 44 | 44 | 一致 |
| duration | `dur-base` | 200 | 200 | 200 | 一致 |
| duration | `dur-fast` | 120 | 120 | 120 | 一致 |
| duration | `dur-slow` | 320 | 320 | 320 | 一致 |

> 表中显示的是归一后的值（色=8 位 ARGB，尺寸=数值，动效=ms）。原始写法见 §5。

## 3. 不一致 / 缺失

- 无不一致、无缺失：15 个色 token ×2 档、8 个尺寸、3 个动效时长在「方案 / 鸿蒙 / 安卓」三方完全一致。
## 4. 规范未覆盖的实现项（平台扩展，信息项）

| 端 | 实现名 | 值 | 建议规范 token 名 |
|---|---|---|---|
| 安卓 | `Dimens.LatencyBadgeWidth` | 72.dp | `latency-badge-width`（§5.3 未收录） |
| 安卓 | `Dimens.ActionIconColumn` | 24.dp | `action-icon-column`（§5.3 未收录） |
| 安卓 | `Dimens.ActionItemHeight` | 48.dp | `action-item-height`（§5.3 未收录） |
| 安卓 | `Dimens.StatusDotSize` | 8.dp | `status-dot-size`（§5.3 未收录） |
| 安卓 | `Dimens.SpacingXs` | 4.dp | `spacing-xs`（§5.3 未收录） |
| 安卓 | `Dimens.SpacingSm` | 8.dp | `spacing-sm`（§5.3 未收录） |
| 安卓 | `Dimens.SpacingMd` | 12.dp | `spacing-md`（§5.3 未收录） |
| 安卓 | `Dimens.SpacingLg` | 16.dp | `spacing-lg`（§5.3 未收录） |
| 安卓 | `Dimens.SpacingXl` | 24.dp | `spacing-xl`（§5.3 未收录） |

这些是安卓侧为布局细化自加的尺寸（徽章宽、图标列、间距梯度等），规范 §5.3 没有对应条目，因此不参与三向判定；建议下一版 §5.3 补齐或明确「平台可扩展」。

## 5. 原始写法与语义等价说明

| token | 方案原文 | 鸿蒙原文 | 安卓原文 | 说明 |
|---|---|---|---|---|
| `focus-ring` | rgba(52,211,153,.55) | #8C34D399 | 0x8C34D399 | rgba→ARGB 归一后相等，见 §0 |
| `focus-ring` | rgba(5,150,105,.45) | #73059669 | 0x73059669 | rgba→ARGB 归一后相等，见 §0 |
| `motion-curve` | `cubic-bezier(0.2,0,0,1)` | `Curve.Friction`（ArkUI 内置曲线表达） | `AnimEasingX=0.2f（仅声明 x1）` | 曲线是声明式语义：鸿蒙用 Curve.Friction 声明「等价于」该贝塞尔，安卓仅存 x1=0.2f；**不做逐字判定**，需真机动效走查确认 |
| `tag-palette` | `#89B4FA` `#A6E3A1` `#F9E2AF` `#F38BA8` `#CBA6F7` `#94E2D5` | `#89B4FA` `#A6E3A1` `#F9E2AF` `#F38BA8` `#CBA6F7` `#94E2D5` | `#89B4FA` `#A6E3A1` `#F9E2AF` `#F38BA8` `#CBA6F7` `#94E2D5` | 六色标签盘，三方逐色相等 |

## 6. 生成入口

```
node tools/gen-mobile-tokens.mjs            # 校验（不一致 → exit 1），并刷新本报告
node tools/gen-mobile-tokens.mjs --write    # 抽规范值 → tools/mobile-tokens.json + build/gen/mobile-tokens/{Theme.gen.ets,Theme.gen.kt}
```

`tools/mobile-tokens.json` 是规范值的机器可读种子（单一事实源），两端生成片段由它派生；禁止再手抄色值（§5.2 落地方式要求）。
