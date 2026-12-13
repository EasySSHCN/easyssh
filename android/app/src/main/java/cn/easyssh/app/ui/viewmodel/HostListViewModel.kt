package cn.easyssh.app.ui.viewmodel

import cn.easyssh.app.ui.HostStore
import cn.easyssh.app.ui.SshHost
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn

/**
 * 会话列表轻量 ViewModel（§5.5：搜索 = 主机/名称/备注模糊匹配；分组 = 单选过滤胶囊）。
 * 页面用 remember { HostListViewModel(LocalHostStore.current) } 持有，无需 lifecycle 扩展。
 */
class HostListViewModel(private val store: HostStore) {

    // map/combine 只产出 Flow；页面按 StateFlow 消费，统一在此收敛（ad-found 修编译类型不匹配）
    private val scope = CoroutineScope(Dispatchers.Default + SupervisorJob())

    private val _query = MutableStateFlow("")
    val query: StateFlow<String> = _query.asStateFlow()

    private val _selectedGroup = MutableStateFlow<String?>(null) // null = 全部
    val selectedGroup: StateFlow<String?> = _selectedGroup.asStateFlow()

    /** 分组集合（去重、非空） */
    val groups: StateFlow<List<String>> = store.hosts.map { list ->
        list.map { it.groupName }.filter { it.isNotBlank() }.distinct()
    }.stateIn(scope, SharingStarted.Eagerly, emptyList())

    /** 过滤结果：分组 + 搜索（主机/名称/备注） */
    val filtered: StateFlow<List<SshHost>> = combine(store.hosts, _query, _selectedGroup) { hosts, q, g ->
        hosts.filter { h ->
            val inGroup = g == null || h.groupName == g
            val inSearch = q.isBlank() ||
                h.name.contains(q, ignoreCase = true) ||
                h.host.contains(q, ignoreCase = true) ||
                h.comment.contains(q, ignoreCase = true)
            inGroup && inSearch
        }
    }.stateIn(scope, SharingStarted.Eagerly, emptyList())

    fun setQuery(q: String) { _query.value = q }

    fun selectGroup(group: String?) { _selectedGroup.value = group }

    suspend fun delete(id: String) = store.delete(id)

    suspend fun clone(id: String): String? = store.clone(id)

    suspend fun queryLocation(id: String): String? = store.queryLocation(id)

    suspend fun pingAll(): Map<String, Int?> = store.pingAll()
}
