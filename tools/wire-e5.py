# -*- coding: utf-8 -*-
"""E5/6.4.6 接线：ResumableTransferStore → NotifyCenter（进度/状态），MainActivity 初始化。"""
import io, os

base = r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\src\main\java\cn\easyssh\app"
p_store = os.path.join(base, r"bridge\PersistentStores.kt")
p_main = os.path.join(base, r"MainActivity.kt")

src = io.open(p_store, encoding="utf-8").read()
changed = []

# 1) onProgress 末尾：更新通知
old = """        val list = _tasks.value.toMutableList()
        val idx = list.indexOfFirst { it.id == id }
        if (idx >= 0) list[idx] = updated else list.add(0, updated)
        _tasks.value = list
    }"""
new = """        val list = _tasks.value.toMutableList()
        val idx = list.indexOfFirst { it.id == id }
        if (idx >= 0) list[idx] = updated else list.add(0, updated)
        _tasks.value = list
        // E5/6.4.6：通知栏常驻进度（前台服务由 NotifyCenter 按 RUNNING 数启停）
        try {
            cn.easyssh.app.notify.NotifyCenter.onProgress(
                updated.displayName, transferred, total, runningCountLocked(),
            )
        } catch (_: Throwable) {
            // 通知失败不影响传输
        }
    }

    /** 当前 RUNNING 任务数（供通知/前台服务判定） */
    private fun runningCountLocked(): Int =
        _tasks.value.count { it.state == TransferState.RUNNING }"""
if old in src:
    src = src.replace(old, new, 1)
    changed.append("onProgress")

# 2) complete
old_c = """    fun complete(id: String, total: Long) {
        val task = task(id) ?: return
        val t = if (total > 0) total else task.transferredBytes
        putSync(task.copy(totalBytes = t, transferredBytes = t, speedBps = 0, state = TransferState.DONE))
    }"""
new_c = """    fun complete(id: String, total: Long) {
        val task = task(id) ?: return
        val t = if (total > 0) total else task.transferredBytes
        putSync(task.copy(totalBytes = t, transferredBytes = t, speedBps = 0, state = TransferState.DONE))
        try {
            cn.easyssh.app.notify.NotifyCenter.onState(task.displayName, TransferState.DONE, runningCountLocked())
        } catch (_: Throwable) {
        }
    }"""
if old_c in src:
    src = src.replace(old_c, new_c, 1)
    changed.append("complete")

# 3) pauseFromRust
old_p = """        putSync(task.copy(state = TransferState.PAUSED, speedBps = 0))
        Log.i(TAG, "transfer $id paused (TRANSFER_CANCELED, .part kept)")"""
new_p = """        putSync(task.copy(state = TransferState.PAUSED, speedBps = 0))
        Log.i(TAG, "transfer $id paused (TRANSFER_CANCELED, .part kept)")
        try {
            cn.easyssh.app.notify.NotifyCenter.onState(task.displayName, TransferState.PAUSED, runningCountLocked())
        } catch (_: Throwable) {
        }"""
if old_p in src:
    src = src.replace(old_p, new_p, 1)
    changed.append("pause")

# 4) fail
old_f = """        putSync(task.copy(state = TransferState.FAILED, speedBps = 0))"""
new_f = """        putSync(task.copy(state = TransferState.FAILED, speedBps = 0))
        try {
            cn.easyssh.app.notify.NotifyCenter.onState(task.displayName, TransferState.FAILED, runningCountLocked())
        } catch (_: Throwable) {
        }"""
if old_f in src:
    src = src.replace(old_f, new_f, 1)
    changed.append("fail")

io.open(p_store, "w", encoding="utf-8", newline="").write(src)
print("store hooks:", changed)

# 5) MainActivity 初始化 NotifyCenter
if os.path.exists(p_main):
    m = io.open(p_main, encoding="utf-8").read()
    if "NotifyCenter.init" not in m:
        anchor = "class MainActivity"
        idx = m.find(anchor)
        # 在 onCreate 的第一行插入
        oi = m.find("override fun onCreate(")
        if oi > 0:
            brace = m.find("{", oi)
            if brace > 0:
                ins = "\n        // E5/6.4.6：通知渠道初始化（传输进度常驻通知 + 前台服务）\n        cn.easyssh.app.notify.NotifyCenter.init(applicationContext)\n"
                m = m[:brace + 1] + ins + m[brace + 1:]
                io.open(p_main, "w", encoding="utf-8", newline="").write(m)
                print("MainActivity: NotifyCenter.init 已插入")
        else:
            print("MainActivity: 未找到 onCreate")
    else:
        print("MainActivity: 已存在 init")
