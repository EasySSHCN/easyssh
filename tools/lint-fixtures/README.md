# 规则自测夹具（静态检查回归用）

这些目录是**静态检查的回归夹具**，不是业务代码，不参与编译（在 `tools/` 下，Gradle / hvigor 源码集都不包含）。

## 一、`tools/lint-android-bottom-insets.py`

| 目录 | 内容 | 期望结果 |
|---|---|---|
| `android-bottom-insets/` | `HostEditScreen.kt` = **F-34 修复前**的原样源码（`git show HEAD:android/.../HostEditScreen.kt`）| `G1 = 1`，退出码 **1** |
| `android-bottom-insets-whitelist/` | 同上，但在 `bottomBar` 的按钮行上方插了一行 `// inset-ok: …` | `G1 = 0`、`白名单跳过 1`，退出码 **0** |

跑法：

```bash
python tools/lint-android-bottom-insets.py --dir tools/lint-fixtures/android-bottom-insets
python tools/lint-android-bottom-insets.py --dir tools/lint-fixtures/android-bottom-insets-whitelist
```

## 二、`tools/lint-harmony-overlay-order.py`

| 目录 | 内容 | 期望结果 |
|---|---|---|
| `harmony-overlay-order-bug/` | `Stack()` 第一个子节点是 `if (...Open) { this.handoffDialog() }`，其后是不透明全屏主列表（**F-38 情形① 修复前**形态） | `G1 = 1`，退出码 **1** |
| `harmony-overlay-order-whitelist/` | 同上，但在 `if (` 上一行标了 `// overlay-ok: …` | `G1 = 0`、`白名单放行 1`，退出码 **0** |
| `harmony-overlay-order-ok/` | 两种正解：方案 A 弹层走 `bindContentCover`（Stack 内无弹层子节点）、方案 B `if` 块移到 Stack 最后一个子节点 | `G1 = 0`，退出码 **0** |

跑法：

```bash
python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-bug
python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-whitelist
python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-ok
```

## 为什么保留"坏的"源码

### F-34（安卓编辑页底部按钮）
真机证据：编辑页底部「保存」按钮距屏底仅 **129px**（屏高 2376），触摸被系统手势区吞掉。
成因是 `Scaffold(bottomBar = { Row { Button(...) } })` —— Material3 Scaffold **只给 content 施加
`contentWindowInsets`，不会给 bottomBar 加 navigationBars inset**，按钮行直接贴到屏幕底边。

### F-38 情形①（鸿蒙接力弹层整层点不到）
真机证据：`HostList.ets` 的 `Stack()` 第一个子节点是接力弹层 `if (this.handoffOpen) { this.handoffDialog() }`，
其后才是主列表 `Column`（不透明 `bg-primary` + `width/height 100%`）。Stack 内**后绘制者抢命中**：
点弹层内「粘贴解析」hilog 无任何行、点「取消」弹层也不关闭。
注意这不是 `onClick` 写法问题（那两处本来就是 `Row{Text}.onClick`），所以
`lint-harmony-clickable.py` 的 G1 拦不住，必须靠本规则。

保留这两份"坏的"源码，是为了让规则**每一次改动都能被验证仍然抓得住原模式**（防止有人把解析
逻辑改崩而静默失去检测能力）。修改规则后请重跑上面几条命令，确认计数与退出码仍符合表格。

