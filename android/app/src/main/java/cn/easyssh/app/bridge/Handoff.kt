package cn.easyssh.app.bridge

/**
 * E6 扫码接力 · handoff URI 解析（Android 侧，与鸿蒙 `common/handoff.ets` 同语义）。
 *
 * `easyssh://handoff?v=1&name=lab&host=1.2.3.4&port=22&user=root&auth=password&fp=SHA256:xxx`
 *
 * 安全口径（设计文档 §2.2.3）：**二维码里不放密码**，只传主机/端口/用户名/指纹；
 * token 若存在只作为字段透传，不落盘。解析失败返回 [HandoffResult.Bad]。
 */
object Handoff {

    private const val SCHEME = "easyssh://"
    private const val ACTION = "handoff"

    data class Draft(
        val name: String,
        val host: String,
        val port: Int,
        val user: String,
        val fingerprint: String,
        val auth: String,
        val hasToken: Boolean,
        val version: Int,
    )

    sealed interface HandoffResult {
        data class Ok(val draft: Draft) : HandoffResult
        data class Bad(val reason: String) : HandoffResult
    }

    fun parse(uri: String?): HandoffResult {
        val raw = uri?.trim().orEmpty()
        if (raw.isEmpty()) return HandoffResult.Bad("empty")
        if (!raw.lowercase().startsWith(SCHEME)) return HandoffResult.Bad("scheme")

        val rest = raw.substring(SCHEME.length)
        val q = rest.indexOf('?')
        val action = (if (q >= 0) rest.substring(0, q) else rest).trimEnd('/')
        if (!action.equals(ACTION, ignoreCase = true)) return HandoffResult.Bad("action")

        val query = if (q >= 0) rest.substring(q + 1) else ""
        val map = HashMap<String, String>()
        query.split('&').forEach { pair ->
            if (pair.isEmpty()) return@forEach
            val eq = pair.indexOf('=')
            val k = (if (eq >= 0) pair.substring(0, eq) else pair).lowercase()
            val v = if (eq >= 0) pair.substring(eq + 1) else ""
            map[k] = runCatching { java.net.URLDecoder.decode(v, "UTF-8") }.getOrDefault(v)
        }

        val host = map["host"].orEmpty()
        if (host.isEmpty()) return HandoffResult.Bad("host")

        val portRaw = map["port"]?.toIntOrNull() ?: 22
        val port = if (portRaw in 1..65535) portRaw else 22
        val user = map["user"].takeUnless { it.isNullOrBlank() } ?: "root"
        val name = map["name"].takeUnless { it.isNullOrBlank() } ?: "$user@$host"

        return HandoffResult.Ok(
            Draft(
                name = name,
                host = host,
                port = port,
                user = user,
                fingerprint = map["fp"].orEmpty(),
                auth = map["auth"] ?: "password",
                hasToken = !map["token"].isNullOrEmpty(),
                version = map["v"]?.toIntOrNull() ?: 1,
            ),
        )
    }

    fun build(d: Draft): String {
        val enc = { s: String -> java.net.URLEncoder.encode(s, "UTF-8") }
        var s = "${SCHEME}${ACTION}?v=${d.version}&name=${enc(d.name)}&host=${enc(d.host)}" +
            "&port=${d.port}&user=${enc(d.user)}&auth=${enc(d.auth)}"
        if (d.fingerprint.isNotEmpty()) s += "&fp=${enc(d.fingerprint)}"
        return s
    }
}
