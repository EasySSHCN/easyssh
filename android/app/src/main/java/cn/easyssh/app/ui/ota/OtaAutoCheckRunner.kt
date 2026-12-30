package cn.easyssh.app.ui.ota

import android.os.Build
import android.util.Log
import cn.easyssh.app.BuildConfig
import cn.easyssh.app.bridge.OtaError
import cn.easyssh.app.bridge.SshBridge
import cn.easyssh.app.ui.OTA_MANIFEST_DEFAULT_URL
import cn.easyssh.app.ui.SettingsStore
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** 自动检查发现的待提示更新（全局对话框展示用；不参与安装/校验判断）。 */
data class OtaNotice(
    val version: String,
    val versionCode: Long,
    val notes: String,
    val size: Long,
)

/** 全局「发现新版本」提示状态：自动检查写入，EasySSHApp 消费并弹 AlertDialog。 */
object OtaUpdateNotifier {
    val pending = MutableStateFlow<OtaNotice?>(null)
}

/**
 * 启动后延迟自动检查（统一 mobile 清单；§2.3）。
 *
 * 判定顺序（全部在 [Dispatchers.IO] 上执行，不阻塞主线程）：
 *   1. 读取 `ota_auto_check_policy`（非法值归一为默认 Daily）；
 *   2. `Off` → 直接返回 null（不检查、不写时间）；
 *   3. 非 `Startup` 且 `policy.shouldAutoCheck(now, otaLastCheckAt)` 为 false → 不检查、不写时间；
 *   4. 到期 → `SshBridge.otaCheckMobile(...)`（固定官方清单地址；installId 仅传给 Rust 做灰度分桶，
 *      **不写入任何日志**）；
 *   5. 解析回包：凡拿到合法 JSON 且 `signatureVerified == true` 即视为**检查成功**
 *      （无论 `updateAvailable` true/false、是否 `rolloutExcluded`），此时才写入 `otaLastCheckAt`；
 *      `updateAvailable == true` 时构造 [OtaNotice] 返回，否则返回 null；
 *   6. **失败不写成功时间**：异常、验签失败（`signatureVerified != true`）、JSON 格式失败、
 *      网络重试耗尽均不写 `otaLastCheckAt`，仅记日志，不抛给调用方。
 *
 * 网络失败重试（P2-1）：
 *   - 仅对可重试错误重试：`OtaError.code(t.message) == OtaError.NET`，或未包成 `OTA_*` 的
 *     网络/超时异常（[SocketTimeoutException] / [UnknownHostException] / [ConnectException] /
 *     [IOException]）；总尝试次数最多 [MAX_ATTEMPTS] = 3 次；
 *   - 两次失败之间指数退避：第 1 次失败后 [RETRY_BASE_DELAY_MS]（1s），第 2 次失败后 2s；
 *   - `OTA_SIG` / `OTA_FORMAT` / `OTA_VERSION` / `OTA_ARG` / `OTA_PUBKEY` / `OTA_HASH` / `OTA_IO`
 *     等永久错误不重试；JSON 解析失败同样不重试；
 *   - 取消（[CancellationException]）立即传播，不重试、不写时间。
 */
object OtaAutoCheckRunner {

    private const val TAG = "EasySSHOta"

    /** 总尝试次数上限（含首次） */
    private const val MAX_ATTEMPTS = 3

    /** 指数退避基数：1s、2s（[MAX_ATTEMPTS] = 3 时最多两次退避） */
    private const val RETRY_BASE_DELAY_MS = 1_000L

    /**
     * 若当前策略到期则执行一次自动检查。
     * 成功发现可用更新时返回 [OtaNotice] 并写入 [OtaUpdateNotifier.pending]；否则返回 null。
     * 本函数不向调用方抛出异常（协程取消除外）。
     */
    suspend fun runIfDue(settings: SettingsStore): OtaNotice? {
        return try {
            withContext(Dispatchers.IO) { runIfDueInner(settings) }
        } catch (ce: CancellationException) {
            throw ce
        } catch (t: Throwable) {
            Log.w(TAG, "auto check aborted: ${t.javaClass.simpleName}")
            null
        }
    }

    private suspend fun runIfDueInner(settings: SettingsStore): OtaNotice? {
        val policy = OtaAutoCheckPolicy.fromStorage(settings.otaAutoCheckPolicy.value)
        if (policy == OtaAutoCheckPolicy.Off) {
            Log.d(TAG, "auto check skipped: policy=off")
            return null
        }
        val now = System.currentTimeMillis()
        if (policy != OtaAutoCheckPolicy.Startup &&
            !policy.shouldAutoCheck(now, settings.otaLastCheckAt.value)
        ) {
            Log.d(TAG, "auto check not due: policy=${policy.key}")
            return null
        }
        val channel = settings.otaChannel.value
        Log.i(TAG, "auto check start: policy=${policy.key} channel=$channel")

        var attempt = 0
        while (true) {
            attempt++
            try {
                // installId 仅作为参数传入 Rust 做灰度分桶，不写日志
                val raw = SshBridge.otaCheckMobile(
                    OTA_MANIFEST_DEFAULT_URL,
                    BuildConfig.VERSION_NAME,
                    BuildConfig.VERSION_CODE.toLong(),
                    settings.otaInstallId(),
                    channel,
                    Build.SUPPORTED_ABIS.joinToString(","),
                    Build.VERSION.SDK_INT,
                )
                val o = JSONObject(raw)
                if (!o.optBoolean("signatureVerified", false)) {
                    // 合法 JSON 但验签未通过：永久性失败，不写成功时间、不重试
                    Log.w(TAG, "auto check rejected: signatureVerified=false attempt=$attempt/$MAX_ATTEMPTS")
                    return null
                }
                // 检查成功（已是最新 / 灰度未命中 / 发现更新）→ 记录上次成功检查时间
                try {
                    settings.setOtaLastCheckAt(System.currentTimeMillis())
                } catch (ce: CancellationException) {
                    throw ce
                } catch (t: Throwable) {
                    Log.w(TAG, "update last check time failed: ${t.javaClass.simpleName}")
                }
                val notice = if (o.optBoolean("updateAvailable", false)) {
                    OtaNotice(
                        version = o.optString("version"),
                        versionCode = o.optLong("versionCode", 0L),
                        notes = o.optString("notes"),
                        size = o.optLong("size", 0L),
                    )
                } else {
                    null
                }
                Log.i(
                    TAG,
                    "auto check done attempt=$attempt/$MAX_ATTEMPTS: update=${notice != null} " +
                        "rolloutExcluded=${o.optBoolean("rolloutExcluded", false)}",
                )
                return notice
            } catch (ce: CancellationException) {
                throw ce
            } catch (t: Throwable) {
                val code = OtaError.code(t.message)
                val retryable = isRetryable(t)
                val exhausted = !retryable || attempt >= MAX_ATTEMPTS
                // 只记策略/渠道/尝试次数/异常类名/OTA 分类；绝不打印 installId/原始参数
                Log.w(
                    TAG,
                    "auto check failed attempt=$attempt/$MAX_ATTEMPTS: ${t.javaClass.simpleName} " +
                        "code=$code retryable=$retryable",
                )
                if (exhausted) return null
                val backoffMs = RETRY_BASE_DELAY_MS shl (attempt - 1) // 1s, 2s
                delay(backoffMs)
            }
        }
    }

    /** 是否属于可重试的网络/超时错误（永久性 OTA_* 错误不重试）。 */
    private fun isRetryable(t: Throwable): Boolean {
        val code = OtaError.code(t.message)
        if (code == OtaError.NET) return true
        // 已是明确的永久性 OTA 分类（SIG/FORMAT/VERSION/ARG/PUBKEY/HASH/IO 等）→ 不重试
        if (code != OtaError.UNKNOWN) return false
        // 未包成 OTA_* 的纯网络/超时异常
        return t is SocketTimeoutException ||
            t is UnknownHostException ||
            t is ConnectException ||
            t is IOException
    }
}
