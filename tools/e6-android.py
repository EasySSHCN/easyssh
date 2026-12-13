# -*- coding: utf-8 -*-
"""E6 安卓：HostListScreen 加 HandoffImportDialog（粘贴解析 → 保存并进入编辑），Nav 接线。"""
import io, os

base = r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\src\main\java\cn\easyssh\app\ui"
p_list = os.path.join(base, r"pages\HostListScreen.kt")
p_nav = os.path.join(base, r"EasySSHNav.kt")

# ---------- 1) HostListScreen：新增对话框 composable ----------
src = io.open(p_list, encoding="utf-8").read()
dialog = '''
/**
 * E6 扫码接力导入弹层：粘贴 `easyssh://handoff?...`（或由外部扫码器写入剪贴板）→ 解析 → 保存并进入编辑。
 * 说明：二维码里不含密码（设计 §2.2.3），保存后仍需首次连接时输入凭据。
 */
@Composable
fun HandoffImportDialog(
    onDismiss: () -> Unit,
    onImported: (name: String, host: String, port: Int, user: String, fp: String) -> Unit,
) {
    val clipboard = LocalContext.current.getSystemService(android.content.ClipboardManager::class.java)
    var text by remember { mutableStateOf("") }
    var msg by remember { mutableStateOf("") }
    var draft by remember { mutableStateOf<cn.easyssh.app.bridge.Handoff.Draft?>(null) }

    fun parseNow(v: String) {
        when (val r = cn.easyssh.app.bridge.Handoff.parse(v)) {
            is cn.easyssh.app.bridge.Handoff.HandoffResult.Ok -> {
                draft = r.draft
                msg = if (r.draft.hasToken) "已解析（含一次性 token，不入库）" else "已解析"
            }
            is cn.easyssh.app.bridge.Handoff.HandoffResult.Bad -> {
                draft = null
                msg = when (r.reason) {
                    "empty" -> "内容为空"
                    "scheme" -> "不是 easyssh:// 链接"
                    "action" -> "不是 handoff 链接"
                    else -> "缺少 host 参数"
                }
            }
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { EText(stringResource(R.string.host_scan_import)) },
        text = {
            Column(Modifier.fillMaxWidth()) {
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    modifier = Modifier.fillMaxWidth(),
                    label = { EText("easyssh://handoff?…", maxLines = 1) },
                    maxLines = 3,
                )
                Spacer(Modifier.height(Dimens.SpacingXs))
                Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingXs)) {
                    SmallAction("粘贴") {
                        val clip = clipboard?.primaryClip
                        val s = if (clip != null && clip.itemCount > 0) {
                            clip.getItemAt(0).coerceToText(LocalContext.current).toString()
                        } else {
                            ""
                        }
                        text = s
                        parseNow(s)
                    }
                    SmallAction("解析") { parseNow(text) }
                }
                val d = draft
                if (d != null) {
                    Spacer(Modifier.height(Dimens.SpacingXs))
                    EText("${d.name}  ${d.user}@${d.host}:${d.port}", maxLines = 1)
                    if (d.fingerprint.isNotEmpty()) {
                        EText("指纹 ${d.fingerprint}", maxLines = 1)
                    }
                }
                if (msg.isNotEmpty()) {
                    Spacer(Modifier.height(Dimens.SpacingXs))
                    EText(msg, maxLines = 2)
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = draft != null,
                onClick = {
                    val d = draft ?: return@TextButton
                    onImported(d.name, d.host, d.port, d.user, d.fingerprint)
                },
            ) { EText("保存并连接", maxLines = 1) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { EText("取消", maxLines = 1) }
        },
    )
}

@Composable
private fun SmallAction(label: String, onClick: () -> Unit) {
    TextButton(onClick = onClick) { EText(label, maxLines = 1) }
}
'''
if "HandoffImportDialog" not in src:
    src = src.rstrip() + "\n" + dialog

# 需要的最小 import（缺则补）
need = [
    ("import androidx.compose.runtime.getValue", "import androidx.compose.runtime.*"),
    ("import androidx.compose.ui.platform.LocalContext", "import androidx.compose.ui.platform.LocalContext"),
    ("import androidx.compose.foundation.layout.Spacer", "import androidx.compose.foundation.layout.Spacer"),
    ("import androidx.compose.material3.AlertDialog", "import androidx.compose.material3.AlertDialog"),
    ("import androidx.compose.material3.OutlinedTextField", "import androidx.compose.material3.OutlinedTextField"),
    ("import androidx.compose.material3.TextButton", "import androidx.compose.material3.TextButton"),
]
for marker, imp in need:
    if marker not in src:
        src = src.replace("import androidx.compose.runtime.Composable", "import androidx.compose.runtime.Composable\n" + imp, 1)

io.open(p_list, "w", encoding="utf-8", newline="").write(src)
print("HostListScreen: dialog added")

# ---------- 2) Nav 接线 ----------
nav = io.open(p_nav, encoding="utf-8").read()
old = '                    onScanImport = { /* 扫码接力 E6：接线 */ },'
new = '''                    onScanImport = { scanOpen = true },'''
if old in nav:
    nav = nav.replace(old, new, 1)

# 需要 scanOpen 状态
anchor = "            when (tab) {"
if "var scanOpen" not in nav:
    nav = nav.replace(anchor, "            var scanOpen by remember { mutableStateOf(false) }\n" + anchor, 1)

# 渲染对话框（放在 Column 之后；用 same composable 作用域）
tail_anchor = """                MainTab.HOSTS -> HostListScreen("""
if "HandoffImportDialog(" not in nav:
    # 在 when 块结束后插入：找到 "            }\n" 对应 when 的结束较难，改为在 HOSTS 分支外单独插
    nav = nav.replace(
        "        }\n    }\n}",
        """        }
        if (scanOpen) {
            HandoffImportDialog(
                onDismiss = { scanOpen = false },
                onImported = { name, host, port, user, fp ->
                    scanOpen = false
                    val rec = cn.easyssh.app.ui.SshHost(
                        id = "host_" + System.currentTimeMillis(),
                        name = name,
                        host = host,
                        port = port,
                        user = user,
                        note = if (fp.isNotEmpty()) "扫码接力 · " + fp else "扫码接力",
                    )
                    LocalHostStore.current.upsert(rec)
                    navController.navigate(Routes.hostEdit(rec.id))
                },
            )
        }
    }
}""",
        1,
    )

io.open(p_nav, "w", encoding="utf-8", newline="").write(nav)
print("Nav: wired")
