package cn.easyssh.app.bridge

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * 安卓 OTA 安装落地（F-OTA 收尾）。
 *
 * 链路：`SshBridge.otaDownload` 把 APK 落到 `context.filesDir/ota/<name>.apk`
 * （Rust 侧已完成 SHA-256 校验，失败包不会留盘）→ 本对象用 FileProvider 把它
 * 交给系统安装器（`ACTION_VIEW` + `application/vnd.android.package-archive`）。
 *
 * 与 manifest 的 FileProvider 配置强耦合：
 * - `AndroidManifest.xml` 里的 `<provider android:authorities="${applicationId}.fileprovider">`
 *   → `res/xml/file_paths.xml` 只暴露 `<files-path path="ota/">` 一项，
 *   即安装器能读到的唯一目录就是 OTA 下载目录（不暴露私有数据面）。
 * - 因此 [OtaBridge.DEST_SUBDIR] 必须与 `file_paths.xml` 的 path 前缀保持一致。
 *
 * 未知来源安装（Android 8.0+ 按应用粒度）：未授权时 [install] 不发起安装，
 * 返回 [ERR_PERMISSION]，由 UI 引导用户去 [openInstallPermissionSettings] 授权后重试。
 */
object OtaInstaller {

    /** 下载目录子名（Rust dest_dir = filesDir/ota；必须与 res/xml/file_paths.xml 一致） */
    const val DEST_SUBDIR = "ota"

    /** [install] 返回值：未授予「安装未知应用」权限 */
    const val ERR_PERMISSION = "NEED_INSTALL_PERMISSION"

    /** OTA 安装包必须使用的 applicationId */
    const val EXPECTED_PACKAGE = "cn.easyssh.app"

    /** release 签名证书 SHA-256（小写十六进制） */
    const val EXPECTED_SIGNING_SHA256 =
        "6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475"

    private const val TAG = "easyssh-ota"

    /** FileProvider authority（AndroidManifest 与 app/build.gradle.kts 的 applicationId 派生） */
    fun authority(context: Context): String = context.packageName + ".fileprovider"

    /**
     * OTA 下载目标目录（绝对路径，交给 Rust `ota_download` 的 destDir）。
     * 首次调用顺手建目录：Rust 侧也会 create_dir_all，这里只是保证 Kotlin 侧判断可用。
     */
    fun destDir(context: Context): String {
        val dir = File(context.filesDir, DEST_SUBDIR)
        if (!dir.isDirectory) dir.mkdirs()
        return dir.absolutePath
    }

    /** 本机 applicationId（清单 versionCode 比较与安装包自带 versionCode 一致性自检用） */
    fun selfVersionCode(context: Context): Long = try {
        @Suppress("DEPRECATION")
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()
    } catch (t: Throwable) {
        android.util.Log.w(TAG, "selfVersionCode failed: ${t.message}")
        0L
    }

    /**
     * 未知来源安装权限（Android 8.0+ 应用级开关；低版本恒 true）。
     * 注意：debug 包用 adb install 时不受此限制，但自更新走系统安装器必须过这一关。
     */
    fun canInstall(context: Context): Boolean = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        try {
            context.packageManager.canRequestPackageInstalls()
        } catch (t: Throwable) {
            android.util.Log.w(TAG, "canRequestPackageInstalls failed: ${t.message}")
            false
        }
    } else {
        true
    }

    /** 跳「安装未知应用」授权页（各家 ROM 可能要二级页；失败退到安全设置首页） */
    fun openInstallPermissionSettings(context: Context): Boolean {
        val candidates = listOf(
            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + context.packageName)),
            Intent(Settings.ACTION_SECURITY_SETTINGS),
        )
        for (i in candidates) {
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                context.startActivity(i)
                return true
            } catch (t: Throwable) {
                android.util.Log.w(TAG, "open settings failed (${i.action}): ${t.message}")
            }
        }
        return false
    }

    /** 读取当前已安装版本；失败返回 null，供安装预检 fail-closed。 */
    private fun installedVersionCodeOrNull(context: Context): Long? = try {
        @Suppress("DEPRECATION")
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
    } catch (t: Throwable) {
        android.util.Log.w(TAG, "installed version code read failed")
        null
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { b -> (b.toInt() and 0xff).toString(16).padStart(2, '0') }

    /**
     * 安装前 APK 元数据预检（fail-closed）。
     *
     * 校验顺序：包名 → APK 内实际 versionCode 与清单一致且严格高于已装版本 → 签名证书指纹。
     * API 28+ 读取 signingInfo.apkContentsSigners；API 26–27 读取 signatures。
     * 任一解析/提取失败或证书不匹配均在拉起系统安装器前返回明确错误。
     *
     * @return null = 校验通过；否则为人类可读错误原因
     */
    @Suppress("DEPRECATION")
    fun verifyApkMetadata(
        context: Context,
        apkPath: String,
        expectedVersionCode: Long,
    ): String? {
        if (expectedVersionCode <= 0L) return "APK 版本校验失败：清单 versionCode 无效"

        val info = try {
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                PackageManager.GET_SIGNATURES
            }
            context.packageManager.getPackageArchiveInfo(apkPath, flags)
        } catch (t: Throwable) {
            android.util.Log.w(TAG, "APK metadata parse failed")
            null
        } ?: return "APK 元数据解析失败：无法读取安装包信息"

        val packageName = info.packageName.orEmpty()
        if (packageName.isBlank()) return "APK 包名校验失败：未读取到包名"
        if (packageName != EXPECTED_PACKAGE) {
            return "APK 包名校验失败：包名必须为 $EXPECTED_PACKAGE，实际为 $packageName"
        }

        val actualVersionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            info.versionCode.toLong()
        }
        if (actualVersionCode != expectedVersionCode) {
            return "APK 版本校验失败：APK 实际 versionCode=$actualVersionCode，" +
                "清单期望 versionCode=$expectedVersionCode"
        }
        val installedVersionCode = installedVersionCodeOrNull(context)
            ?: return "读取当前已安装版本失败，已停止安装"
        if (actualVersionCode <= installedVersionCode) {
            return "APK 版本校验失败：APK versionCode=$actualVersionCode " +
                "不高于当前已安装版本=$installedVersionCode"
        }

        val signatures: Array<out Signature>? = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.signingInfo?.apkContentsSigners
            } else {
                info.signatures
            }
        } catch (t: Throwable) {
            android.util.Log.w(TAG, "APK signing certificate extraction failed")
            return "APK 签名证书提取失败"
        }
        if (signatures.isNullOrEmpty()) return "APK 签名校验失败：未读取到签名证书"
        if (signatures.size != 1) {
            return "APK 签名校验失败：检测到多个签名证书，与单一发布证书不匹配"
        }
        val actualSha256 = try {
            sha256Hex(signatures[0].toByteArray()).lowercase()
        } catch (t: Throwable) {
            android.util.Log.w(TAG, "APK signing certificate digest failed")
            return "APK 签名证书指纹提取失败"
        }
        if (actualSha256.isBlank()) return "APK 签名证书指纹提取失败"
        if (!actualSha256.equals(EXPECTED_SIGNING_SHA256, ignoreCase = true)) {
            return "APK 签名校验失败：证书指纹不匹配（实际 $actualSha256）"
        }
        return null
    }

    /**
     * 拉起系统安装器。
     * @return null = 已成功发起；否则为错误原因（[ERR_PERMISSION] 表示需先授权）
     */
    fun install(context: Context, apkPath: String, expectedVersionCode: Long): String? {
        val f = File(apkPath)
        if (!f.isFile) return "APK 文件不存在: $apkPath"
        if (f.length() <= 0L) return "APK 文件为空: $apkPath"
        verifyApkMetadata(context, apkPath, expectedVersionCode)?.let { return it }
        if (!canInstall(context)) return ERR_PERMISSION
        val uri: Uri = try {
            FileProvider.getUriForFile(context, authority(context), f)
        } catch (t: Throwable) {
            // 典型原因：file_paths.xml 没覆盖 filesDir/ota
            return "FileProvider 生成安装 URI 失败（检查 res/xml/file_paths.xml）: ${t.message}"
        }
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return try {
            context.startActivity(intent)
            android.util.Log.i(TAG, "install intent fired: $apkPath (${f.length()} bytes)")
            null
        } catch (t: Throwable) {
            "启动系统安装器失败: ${t.message}"
        }
    }

    /**
     * 仅用于「新版本对话框」展示安装包大小：HEAD 取 Content-Length。
     *
     * **不参与任何完整性判断**（完整性只看清单签名里的 sha256，Rust 侧已完成），
     * 失败/服务端不给长度一律返回 null，UI 显示「下载时确定」。
     */
    fun probeApkSize(apkUrl: String, timeoutMs: Int = 5000): Long? {
        if (!apkUrl.startsWith("http://") && !apkUrl.startsWith("https://")) return null
        val t0 = SystemClock.elapsedRealtime()
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(apkUrl).openConnection() as HttpURLConnection).apply {
                requestMethod = "HEAD"
                connectTimeout = timeoutMs
                readTimeout = timeoutMs
                instanceFollowRedirects = true
                setRequestProperty("User-Agent", "EasySSH-Android-OTA/1")
            }
            if (conn.responseCode !in 200..299) null
            else conn.contentLengthLong.takeIf { it > 0L }
        } catch (t: Throwable) {
            android.util.Log.w(TAG, "probeApkSize failed: ${t.message}")
            null
        } finally {
            runCatching { conn?.disconnect() }
            android.util.Log.d(TAG, "probeApkSize ${SystemClock.elapsedRealtime() - t0}ms")
        }
    }

    /** 人类可读大小（对话框用；未知返回 null 由 UI 兜底文案） */
    fun formatSize(bytes: Long?): String? {
        if (bytes == null || bytes <= 0L) return null
        val mb = bytes / (1024.0 * 1024.0)
        return if (mb >= 1.0) String.format("%.2f MB", mb) else String.format("%.0f KB", bytes / 1024.0)
    }
}

/**
 * OTA 错误分类（与 `crates/easyssh-android/src/ota.rs` 的 `OTA_*|` 前缀一一对应）。
 *
 * uniffi 会把 Rust 的 `SshError::Ssh { msg }` 包成 `SshException`，`message` 形如
 * `"message=OTA_SIG|清单签名校验失败…"`，因此这里用「找前缀 token」而不是 equals。
 */
object OtaError {

    const val ARG = "OTA_ARG"
    const val PUBKEY = "OTA_PUBKEY"
    const val NET = "OTA_NET"
    const val FORMAT = "OTA_FORMAT"
    const val SIG = "OTA_SIG"
    /** 验签通过但清单版本不高于本机（旧清单回放/同版本重签）→ 拒绝安装 */
    const val VERSION = "OTA_VERSION"
    const val HASH = "OTA_HASH"
    const val IO = "OTA_IO"
    const val UNKNOWN = "OTA_UNKNOWN"

    private val token = Regex("OTA_(ARG|PUBKEY|NET|FORMAT|SIG|VERSION|HASH|IO)")

    /** 分类 token（OTA_ARG/…/OTA_UNKNOWN） */
    fun code(raw: String?): String {
        if (raw.isNullOrBlank()) return UNKNOWN
        return token.find(raw)?.value ?: UNKNOWN
    }

    /**
     * 剥掉 uniffi 包装与 `OTA_XXX|` 前缀，只留 Rust 的可读说明。
     * 例：`message=OTA_NET|清单拉取失败: HTTP 404 …` → `清单拉取失败: HTTP 404 …`
     */
    fun detail(raw: String?): String {
        if (raw.isNullOrBlank()) return ""
        var s = raw.trim()
        // uniffi 0.28 的 SshException.Ssh.message 前缀（不同版本可能是 "msg=" / "message="）
        s = s.removePrefix("message=").removePrefix("msg=").trim()
        val i = s.indexOf('|')
        if (i >= 0 && s.substring(0, i).startsWith("OTA_")) s = s.substring(i + 1).trim()
        return s
    }
}
