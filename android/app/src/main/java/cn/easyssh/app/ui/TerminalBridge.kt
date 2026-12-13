package cn.easyssh.app.ui

import android.webkit.WebView
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * 终端桥接接口：页面（TerminalScreen）通过此接口与 ad-found 提供的 SshBridge 实现解耦。
 * 实现方在 onWebViewReady 内 addJavascriptInterface / 注入 xterm 桥（assets/terminal/index.html）。
 * LocalTerminalBridge 为 null 时页面以离线态渲染（WebView 仍加载页面，状态恒“已断开”）。
 */
interface TerminalBridge {
    /** WebView 加载完成回调；实现方在此完成 JS 桥注入与会话建立 */
    fun onWebViewReady(sessionId: String, webView: WebView)

    /** 直写终端（快捷命令/输入框模式发送，含换行由调用方决定） */
    fun writeToTerminal(sessionId: String, data: String)

    /**
     * 特殊键发送。键令牌：
     * ESC TAB UP DOWN LEFT RIGHT PGUP PGDN HOME END F1..F12
     * 组合键由页面拼前缀：CTRL_ / ALT_ / SHIFT_（如 CTRL_C、CTRL_Z）。
     */
    fun sendSpecialKey(sessionId: String, key: String)

    /** 双指缩放字号后同步到 xterm（px） */
    fun setFontSize(sessionId: String, fontPx: Float)

    /** 查找条：xterm search addon */
    fun findInPage(sessionId: String, query: String, next: Boolean)

    /** 清屏 */
    fun clearScreen(sessionId: String)

    /** 会话状态流（●已连接/◐重连中/○已断开/▲指纹告警） */
    fun observeStatus(sessionId: String): StateFlow<TerminalUiStatus>

    /** 广播模式开关（多会话同步输入；BroadcastScreen 批量勾选后逐会话开启） */
    fun setBroadcast(sessionId: String, enabled: Boolean)

    /** 广播组会话集合（活跃 SessionHandle 注册表的广播子集；终端页 📢 徽章据此高亮） */
    fun observeBroadcast(): StateFlow<Set<String>> = MutableStateFlow(emptySet())

    /** 断开并关闭会话 */
    fun closeSession(sessionId: String)

    /** 手动重连（重连策略 1/2/4/8/16s 上限 30s、共 5 次） */
    fun reconnect(sessionId: String)
}

/** 辅助键条键令牌常量（符号键不参与 i18n，§5.4.3.5） */
object SpecialKeys {
    const val ESC = "ESC"
    const val TAB = "TAB"
    const val CTRL = "CTRL"        // 粘滞修饰键（页面本地处理，不直接发送）
    const val ALT = "ALT"
    const val SHIFT = "SHIFT"
    const val UP = "UP"
    const val DOWN = "DOWN"
    const val LEFT = "LEFT"
    const val RIGHT = "RIGHT"
    const val PGUP = "PGUP"
    const val PGDN = "PGDN"
    const val HOME = "HOME"
    const val END = "END"

    val PAGE_MAIN: List<String> = listOf(
        ESC, TAB, CTRL, ALT, UP, DOWN, LEFT, RIGHT,
        "|", "-", "/", "~", PGUP, PGDN,
    )
    val PAGE_F: List<String> = listOf(
        "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
        "CTRL_C", "CTRL_V", "CTRL_Z", HOME, END,
    )
}
