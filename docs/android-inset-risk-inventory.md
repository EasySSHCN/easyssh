# 安卓底部安全区（navigation bar inset）风险清单（G2 文档）

> 本文件由脚本自动生成，**请勿手改**；重跑即覆盖。
> - 生成时间：2026-12-12 01:33:53
> - 生成命令：`python tools/lint-android-bottom-insets.py`
> - 规则脚本：`tools/lint-android-bottom-insets.py`（缺陷 **F-34**：编辑页底部「保存」距屏底 129px，触摸被手势区吞掉）
> - 扫描范围：`android/app/src/main/java/cn/easyssh/app/ui/**`（`*Screen.kt` + 含 `@Composable` 的 .kt）

## 汇总

| 级别 | 含义 | 处数 | 是否阻断 |
|---|---|---|---|
| G1 | 固定贴屏底的按钮/按钮行，缺导航栏安全区 | 0 | 阻断（退出码 1） |
| G2 | 可滚动页面末尾按钮，滚到底贴近手势区 | 2 | 不阻断 |
| WL | 已标 `// inset-ok` 白名单跳过 | 0 | — |

## 判定规则

1. 站点：`Button/OutlinedButton/TextButton/FilledTonalButton`，位于 `bottomBar = { … }` 内，或位于页面级 `Column` 的最后一项（含包着按钮的 `Row`）；
2. 加固：自站点到页面根 Composable 的祖先链上存在 `navigationBarsPadding()` / `WindowInsets.navigationBars` / `systemBarsPadding()` / `safeDrawing` / `padding(bottom = …)`；
3. **`Scaffold(` 只对 content 算加固，对 `bottomBar` 不算**（M3 Scaffold 不会给 bottomBar 加 inset）——这正是 F-34 的成因；
4. 白名单：目标行或上一行写 `// inset-ok: <理由>`。

## 明细

| 级别 | 文件 | 行 | 控件 | 容器 | 命中原因 |
|---|---|---|---|---|---|
| G2 | `android/app/src/main/java/cn/easyssh/app/ui/pages/FeedbackScreen.kt` | 288 | OutlinedButton @L288 | OutlinedButton | 可滚动页面末尾按钮，滚到底会贴近手势区（SubPageScaffold content 未加 inset） |
| G2 | `android/app/src/main/java/cn/easyssh/app/ui/pages/MeScreen.kt` | 716 | OutlinedButton @L716 | OutlinedButton | 可滚动页面末尾按钮，滚到底会贴近手势区（SubPageScaffold content 未加 inset） |

## 已知盲区（本规则不覆盖，需人工过一眼）

- **非 Material3 Button 家族的可点区域**：`EText(...).clickable {}` / `Modifier.clickable` 的底部整行（例：`TerminalScreen.kt` 底部「快捷命令 / 输入模式」行）不在扫描面内；
- **对话框 / 弹层内按钮**：`AlertDialog` / `ModalBottomSheet` 等有自己的窗口，已跳过；
- **复用卡片组件**（函数名不以 `Screen`/`Page` 结尾）：不是页面级底部入口，已跳过；
- **列表项内按钮**（位于 `LazyColumn`/`LazyRow` 内）：位置随列表内容浮动，已跳过；
- 纯 XML/View 布局页面不在本规则范围内（本项目为 Compose 全接管）。

## 复核方式

```bash
python tools/lint-android-bottom-insets.py --list   # 只看不阻断
python tools/lint-android-bottom-insets.py          # CI/真机前硬闸（G1>0 → 退出码 1）
python tools/lint-android-bottom-insets.py --dir tools/lint-fixtures/android-bottom-insets   # 规则自测：F-34 修复前源码必须报 G1
```
