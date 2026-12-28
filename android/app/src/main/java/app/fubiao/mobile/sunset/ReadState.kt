package app.fubiao.mobile.sunset

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import app.fubiao.mobile.ItemFlag
import app.fubiao.mobile.canMarkReading
import app.fubiao.mobile.str
import app.fubiao.mobile.unread
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * 单次打开文章详情页时的已读/未读访问门禁。
 * 用户在本次访问中主动标为未读后，本页在整个访问期间都不再自动标回已读；
 * 退出再重新进入会创建新的访问实例。
 */
@Stable
internal class ReadVisitGate(val recordId: String) {
    @Volatile
    private var suppressedFlag: Boolean = false
    var autoReadSuppressed by mutableStateOf(false)
        private set

    private var wasRead = false
    /** 看着这次访问的协程；页面所在的整个界面重建后要换一个。 */
    var watcher: CoroutineScope? = null

    /**
     * 本次访问里从已读翻回未读（菜单里标的，或别的设备同步来的），之后不再自动标已读。
     * 在组合里调用，所以只写普通字段。
     */
    fun observe(record: JSONObject) {
        if (!record.unread()) wasRead = true else if (wasRead) suppressedFlag = true
    }

    fun suppressAutoRead() {
        suppressedFlag = true
        autoReadSuppressed = true
    }

    /** 检查是否允许触发自动标已读（纯规则，可用于主线程及后台写入前复核）。 */
    fun shouldAutoMarkRead(
        record: JSONObject?,
        readingReady: Boolean,
        contentVisible: Boolean,
        isCurrentRoute: Boolean,
    ): Boolean {
        if (suppressedFlag || autoReadSuppressed) return false
        if (!readingReady || !contentVisible || !isCurrentRoute) return false
        return record != null && record.str("id") == recordId && record.unread()
    }

    internal fun isSuppressed(): Boolean = suppressedFlag || autoReadSuppressed
}

private val visits = mutableMapOf<String, ReadVisitGate>()

/** 切换账号空间时清空内存中的阅读访问门禁，避免跨账号残留。 */
internal fun clearReadVisits() {
    visits.clear()
}

/**
 * 一次访问从进入详情页算到它离开返回路径：中途去看原文、判断或聊天再回来还是同一次。
 */
@Composable
internal fun rememberReadVisit(app: AppState, recordId: String): ReadVisitGate = remember(app, recordId) {
    val gate = visits.getOrPut(recordId) { ReadVisitGate(recordId) }
    if (gate.watcher !== app.scope) {
        gate.watcher = app.scope
        app.scope.launch {
            val detail = "detail:$recordId"
            snapshotFlow { app.route == detail || detail in app.stack }.first { !it }
            if (visits[recordId] === gate) visits.remove(recordId)
        }
    }
    gate
}

/** 与旧界面一致：只有具备提炼且未归档/未删除、带布尔 `read` 字段的文章支持标已读/未读。 */
internal fun canToggleReadState(record: JSONObject?): Boolean = record?.canMarkReading() == true

internal fun canMarkUnread(record: JSONObject?): Boolean =
    record != null && record.canMarkReading() && !record.unread()

/**
 * 通过 P1 的 `app.write` 执行已读/未读写入，复用旧界面同一操作 `Store.setItemFlag(id, ItemFlag.Read, read)`
 * （入队 `item_flag`，字段 `read`，本机事务提交后再排同步）。
 *
 * 标为未读时会立即在 [gate] 上登记抑制，阻止当前打开页面在同一访问内再次自动标已读。
 */
internal suspend fun setReadState(
    app: AppState,
    recordId: String,
    read: Boolean,
    gate: ReadVisitGate? = null,
): Result<Boolean> {
    if (!read && gate != null && gate.recordId == recordId) {
        gate.suppressAutoRead()
    }
    return app.write {
        setItemFlag(recordId, ItemFlag.Read, read)
    }
}

/**
 * 在延迟 [delayMs] 后尝试自动标已读。
 * 延迟前后与事务内均检查 [gate]，确保用户刚点过「标为未读」时绝不会被并发协程翻回已读。
 */
internal suspend fun autoMarkReadInVisit(
    app: AppState,
    gate: ReadVisitGate,
    delayMs: Long = 1000L,
): Result<Boolean> {
    if (gate.isSuppressed()) return Result.success(false)
    if (delayMs > 0L) delay(delayMs)
    if (gate.isSuppressed()) return Result.success(false)
    return app.write {
        if (gate.isSuppressed()) false
        else if (record(gate.recordId)?.unread() != true) false
        else setItemFlag(gate.recordId, ItemFlag.Read, true)
    }
}
