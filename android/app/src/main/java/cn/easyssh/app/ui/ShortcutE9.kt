package cn.easyssh.app.ui

import android.content.Context
import android.content.Intent
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat

/**
 * E9 桌面快连（P1）：把「最近 4 个会话」发布为桌面长按快捷方式。
 *
 * 设计依据 docs/mobile-ui-design.md §E9：长按图标/小组件可直达最近 4 个会话。
 * 行为：
 *  - 主机列表变化时刷新 4 条动态快捷方式（按 updatedAt 倒序取前 4）；
 *  - 点快捷方式 → 带 `hostId` 拉起 App → [PendingShortcut] 交给导航层直达终端；
 *  - 无主机时清空动态快捷方式（系统会回退到静态项）。
 */
object ShortcutE9 {

    const val ACTION_OPEN_HOST = "cn.easyssh.app.OPEN_HOST"
    const val EXTRA_HOST_ID = "cn.easyssh.app.extra.HOST_ID"
    private const val MAX_SHORTCUTS = 4

    fun update(ctx: Context, hosts: List<SshHost>) {
        runCatching {
            if (hosts.isEmpty()) {
                ShortcutManagerCompat.removeAllDynamicShortcuts(ctx)
                return
            }
            val top = hosts.sortedByDescending { it.updatedAt }.take(MAX_SHORTCUTS)
            val list = top.map { h ->
                val intent = Intent(ctx, Class.forName("cn.easyssh.app.MainActivity")).apply {
                    action = ACTION_OPEN_HOST
                    putExtra(EXTRA_HOST_ID, h.id)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                }
                ShortcutInfoCompat.Builder(ctx, "host_${h.id}")
                    .setShortLabel(h.name.ifBlank { h.host })
                    .setLongLabel("${h.username}@${h.host}:${h.port}")
                    .setIcon(IconCompat.createWithResource(ctx, android.R.drawable.ic_menu_manage))
                    .setIntent(intent)
                    .setRank(0)
                    .build()
            }
            ShortcutManagerCompat.setDynamicShortcuts(ctx, list)
        }
    }
}

/** 快捷方式拉起时暂存待打开的 hostId，导航层消费一次 */
object PendingShortcut {
    @Volatile
    private var hostId: String? = null

    fun put(id: String?) {
        hostId = id
    }

    /** 取一次并清空（避免旋转/重建重复导航） */
    fun consume(): String? {
        val v = hostId
        hostId = null
        return v
    }
}
