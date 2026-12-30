package cn.easyssh.app.ui.ota

/**
 * Android OTA 自动检查策略与渠道的纯 Kotlin 设置模型（无 Android 依赖，可在单测/JVM 直接使用）。
 *
 * 存储值即枚举的 [key]（小写字面量，如 "daily" / "stable"），与 [cn.easyssh.app.ui.SettingsKeys]
 * 中的 `ota_auto_check_policy` / `ota_channel` 配套使用。
 */

private const val HOUR_MS: Long = 60L * 60L * 1000L
private const val DAY_MS: Long = 24L * HOUR_MS

/** Daily/Weekly 的到期判定：从未检查或时钟回拨时返回 true（见 [OtaAutoCheckPolicy.shouldAutoCheck]）。 */
private fun isDue(nowMs: Long, lastCheckAt: Long, intervalMs: Long): Boolean {
    if (lastCheckAt <= 0L) return true // 从未检查
    if (nowMs < lastCheckAt) return true // 时钟回拨：保守允许检查，避免长期漏查
    return nowMs - lastCheckAt >= intervalMs
}

/**
 * OTA 自动检查频率（§2.3：每次启动 / 每天 / 每周 / 关闭；默认每天一次）。
 *
 * 读取到未知/非法字符串时统一回退 [Daily]；写入侧也用 [fromStorage] 归一，保证落盘值始终合法。
 */
enum class OtaAutoCheckPolicy(val key: String) {
    Startup("startup"),
    Daily("daily"),
    Weekly("weekly"),
    Off("off");

    /**
     * 当前策略下是否应触发一次自动检查。
     *
     * - [Startup]：每次都返回 true；何时在启动链路调用由调用方控制，此处不做时间节流。
     * - [Off]：恒为 false。
     * - [Daily] / [Weekly]：距上次检查分别满 24h / 7×24h 才返回 true；从未检查（lastCheckAt <= 0）返回 true。
     *
     * 时钟回拨边界（nowMs < lastCheckAt）：选“保守允许检查”返回 true。
     * 理由：异常的“未来时间戳”若按未到期处理，可能让自动检查被长期静默压制、错过更新；
     * 返回 true 只会多触发一次检查（频率仍受调用方启动链路约束），调用方检查完成后会把
     * lastCheckAt 写回当前时间，异常状态随即自愈。时钟不可信时宁可多查一次，也不长期漏查。
     */
    fun shouldAutoCheck(nowMs: Long, lastCheckAt: Long): Boolean = when (this) {
        Startup -> true
        Off -> false
        Daily -> isDue(nowMs, lastCheckAt, DAY_MS)
        Weekly -> isDue(nowMs, lastCheckAt, 7L * DAY_MS)
    }

    companion object {
        val DEFAULT: OtaAutoCheckPolicy = Daily

        /** 未知/非法值回退 [DEFAULT]（Daily）。 */
        fun fromStorage(raw: String?): OtaAutoCheckPolicy =
            values().firstOrNull { it.key == raw } ?: DEFAULT

        /** 归一为可落盘的合法 key（非法值 → 默认值）。 */
        fun normalize(raw: String?): String = fromStorage(raw).key
    }
}

/**
 * OTA 发布渠道（§2.2：先做 stable/beta 双渠道；默认 Stable）。
 *
 * 读取到未知/非法字符串时回退 [Stable]；setter 归一后落盘。
 */
enum class OtaChannel(val key: String) {
    Stable("stable"),
    Beta("beta");

    companion object {
        val DEFAULT: OtaChannel = Stable

        /** 未知/非法值回退 [DEFAULT]（Stable）。 */
        fun fromStorage(raw: String?): OtaChannel =
            values().firstOrNull { it.key == raw } ?: DEFAULT

        /** 归一为可落盘的合法 key（非法值 → 默认值）。 */
        fun normalize(raw: String?): String = fromStorage(raw).key
    }
}
