package app.shiye.mobile.sunset

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.shiye.mobile.*
import app.shiye.mobile.R
import kotlinx.coroutines.launch
import org.json.JSONObject

internal enum class MoreActionId {
    Archive, Bookmark, Share, Edit,
    Memory, MarkUnread, MarkRead, ViewTalk, RetryTranscribe,
    CancelTask, MakeConclusion, ToggleHistory, ExitSkill,
    Delete,
}

internal data class MoreSpec(
    val topRow: List<MoreActionId>,
    val listItems: List<MoreActionId>,
    val destructive: MoreActionId = MoreActionId.Delete,
)

/** 根据记录类型、当前状态和所在页面生成更多面板动作（纯逻辑，供单测验证）。 */
internal fun buildMoreSpec(
    record: JSONObject,
    inTalk: Boolean,
    paired: Boolean,
    hasConversation: Boolean,
    transcribeQueued: Boolean,
    canShare: Boolean,
    talkBusy: Boolean = false,
    hasConclusion: Boolean = false,
    talkMessageCount: Int = 0,
    hasSkill: Boolean = false,
): MoreSpec {
    val topRow = buildList {
        add(MoreActionId.Archive)
        add(MoreActionId.Bookmark)
        if (canShare) add(MoreActionId.Share)
        add(MoreActionId.Edit)
    }
    val transcribeFailed = record.str("audio_id").isNotBlank() &&
        record.str("transcript_state") in setOf("failed", "unavailable", "cancelled")
    val listItems = buildList {
        add(MoreActionId.Memory)
        if (canMarkUnread(record)) add(MoreActionId.MarkUnread)
        else if (canToggleReadState(record)) add(MoreActionId.MarkRead)
        if (hasConversation && !inTalk) add(MoreActionId.ViewTalk)
        if (transcribeFailed && paired && !transcribeQueued) add(MoreActionId.RetryTranscribe)
        if (Kind.from(record.str("type")) == Kind.task && record.openTask()) add(MoreActionId.CancelTask)
        if (inTalk) {
            if (!talkBusy && !hasConclusion) add(MoreActionId.MakeConclusion)
            if (hasConclusion && talkMessageCount > 1) add(MoreActionId.ToggleHistory)
            if (hasSkill) add(MoreActionId.ExitSkill)
        }
    }
    return MoreSpec(topRow = topRow, listItems = listItems, destructive = MoreActionId.Delete)
}

/** 详情页与聊一聊共用的底部「更多」面板。点一项先关面板再执行。 */
@Composable
internal fun RecordMoreSheet(
    app: AppState,
    record: JSONObject,
    close: () -> Unit,
    onDelete: () -> Unit,
    inTalk: Boolean = false,
    hasConversation: Boolean = false,
    talkBusy: Boolean = false,
    hasConclusion: Boolean = false,
    talkMessageCount: Int = 0,
    showHistory: Boolean = false,
    memoryRoute: String = "memory:${record.str("id")}",
    onToggleHistory: () -> Unit = {},
    onMakeConclusion: () -> Unit = {},
    onExitSkill: () -> Unit = {},
    onCancelTask: (() -> Unit)? = null,
) {
    val c = tones
    val id = record.str("id")
    val archived = record.optBoolean("archived")
    val bookmarked = record.optBoolean("bookmarked")
    val isArticle = Kind.from(record.str("type")) == Kind.article
    val canShare = remember(record) { canShareSunsetRecord(record) }
    val transcribeQueued = app.data.pendingOf(id).any {
        it.kind == "processing" && it.payload.optJSONObject("body")?.str("stage") == "transcribe"
    }
    val spec = remember(
        record, inTalk, app.data.paired, hasConversation, transcribeQueued,
        canShare, talkBusy, hasConclusion, talkMessageCount
    ) {
        buildMoreSpec(
            record = record,
            inTalk = inTalk,
            paired = app.data.paired,
            hasConversation = hasConversation,
            transcribeQueued = transcribeQueued,
            canShare = canShare,
            talkBusy = talkBusy,
            hasConclusion = hasConclusion,
            talkMessageCount = talkMessageCount,
            hasSkill = record.str("skill").isNotBlank(),
        )
    }

    fun runAfterClose(action: () -> Unit) {
        close()
        action()
    }

    fun toggleBookmark() = runAfterClose {
        val target = !bookmarked
        app.scope.launch {
            app.write { setItemFlag(id, ItemFlag.Bookmark, target) }
                .onSuccess { changed ->
                    if (changed) app.say(if (target) "加了书签" else "取消了书签", act = null)
                }
                .onFailure { app.warn("没能保存书签。") }
        }
    }

    fun toggleArchive() = runAfterClose {
        val target = !archived
        val fromJudge = app.route == "judge:$id"
        app.scope.launch {
            app.write {
                val current = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@write false
                if (current.optBoolean("archived") == target) return@write false
                save(current.copy().put("archived", target))
                true
            }.onSuccess { changed ->
                if (!changed) return@onSuccess
                if (target) {
                    app.back()
                    if (fromJudge && app.route == "detail:$id") app.back()
                    app.say("归档了，搜索里还能找到") {
                        app.scope.launch {
                            app.write {
                                val cur = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@write false
                                if (!cur.optBoolean("archived")) return@write false
                                save(cur.copy().put("archived", false))
                                true
                            }.onFailure { app.warn("没能移回来，请再试一次。") }
                        }
                    }
                } else {
                    app.say("移回来了") {
                        app.scope.launch {
                            app.write {
                                val cur = record(id)?.takeIf { it.str("deleted_at").isBlank() } ?: return@write false
                                if (cur.optBoolean("archived")) return@write false
                                save(cur.copy().put("archived", true))
                                true
                            }.onFailure { app.warn("没能归档，请再试一次。") }
                        }
                    }
                }
            }.onFailure {
                app.warn(if (target) "没能归档，请再试一次。" else "没能移回来，请再试一次。")
            }
        }
    }

    fun shareRecord() = runAfterClose {
        if (isArticle) app.go("share:$id") else openSunsetShare(app, record)
    }

    fun toggleRead(read: Boolean) = runAfterClose {
        app.scope.launch {
            setReadState(app, id, read = read)
                .onSuccess { changed -> if (changed) app.say(if (read) "标为已读了" else "标为未读了", act = null) }
                .onFailure { app.warn(if (read) "没能标为已读。" else "没能标为未读。") }
        }
    }

    fun retryTranscribe() = runAfterClose {
        app.scope.launch {
            app.write {
                app.network.queue("POST", "/items/$id/reprocess", json("stage" to "transcribe"), id, "processing")
            }.onSuccess {
                app.say("已安排重新转写", act = null)
            }.onFailure {
                app.warn("没能安排重试转写。")
            }
        }
    }

    fun cancelTask() = runAfterClose {
        if (onCancelTask != null) {
            onCancelTask()
        } else {
            app.scope.launch {
                app.changeTask(id, TaskChange.Drop)
                    .onSuccess { token ->
                        app.say("这件事取消了") {
                            app.scope.launch {
                                app.undoTask(id, token)
                                    .onSuccess { app.say("已撤销", act = null) }
                                    .onFailure { app.warn(it.message ?: "没能撤销。") }
                            }
                        }
                    }
                    .onFailure { app.warn(it.message ?: "没能保存，请再试一次。") }
            }
        }
    }

    Paper(
        close = close,
        visibleHeight = 0.dp,
        padding = PaddingValues(start = 20.dp, top = 18.dp, end = 20.dp, bottom = 20.dp),
        spacing = 0.dp,
    ) {
        // 第一行：等宽图标加文字，不套彩色底块；顶部对齐保证图标排在同一水平线上，大字号下标签可折两行居中。
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
            spec.topRow.forEach { item ->
                when (item) {
                    MoreActionId.Archive -> MoreTopTile(
                        icon = R.drawable.shiye_archive,
                        label = if (archived) "移回来" else "归档",
                        tint = c.ink,
                        modifier = Modifier.weight(1f),
                        onClick = ::toggleArchive,
                    )
                    MoreActionId.Bookmark -> MoreTopTile(
                        icon = if (bookmarked) R.drawable.shiye_bookmark_filled else R.drawable.shiye_bookmark,
                        label = if (bookmarked) "取消书签" else "书签",
                        tint = if (bookmarked) c.rust else c.ink,
                        modifier = Modifier.weight(1f),
                        onClick = ::toggleBookmark,
                    )
                    MoreActionId.Share -> MoreTopTile(
                        icon = R.drawable.shiye_share,
                        label = "分享",
                        tint = c.ink,
                        modifier = Modifier.weight(1f),
                        onClick = ::shareRecord,
                    )
                    MoreActionId.Edit -> MoreTopTile(
                        icon = R.drawable.sunset_pen,
                        label = "改几个字",
                        tint = c.ink,
                        modifier = Modifier.weight(1f),
                        onClick = { runAfterClose { app.go("edit:$id") } },
                    )
                    else -> Unit
                }
            }
        }

        if (spec.listItems.isNotEmpty()) {
            Box(Modifier.padding(vertical = 8.dp).fillMaxWidth().height(1.dp).background(c.soft))
            spec.listItems.forEach { item ->
                when (item) {
                    MoreActionId.Memory -> MoreListRow(R.drawable.shiye_book, "放进知识库") {
                        runAfterClose { app.go(memoryRoute) }
                    }
                    MoreActionId.MarkUnread -> MoreListRow(R.drawable.sunset_read, "标为未读") { toggleRead(false) }
                    MoreActionId.MarkRead -> MoreListRow(R.drawable.sunset_read, "标为已读") { toggleRead(true) }
                    MoreActionId.ViewTalk -> MoreListRow(R.drawable.sunset_chat, "看聊过的") {
                        runAfterClose { app.go("talk:$id") }
                    }
                    MoreActionId.RetryTranscribe -> MoreListRow(R.drawable.sunset_retry, "重试转写") { retryTranscribe() }
                    MoreActionId.CancelTask -> MoreListRow(R.drawable.sunset_cancel, "取消这件事") { cancelTask() }
                    MoreActionId.MakeConclusion -> MoreListRow(R.drawable.shiye_sparkle, "整理成结论") {
                        runAfterClose(onMakeConclusion)
                    }
                    MoreActionId.ToggleHistory -> MoreListRow(
                        R.drawable.shiye_history,
                        if (showHistory) "收起聊过的话" else "看聊过的话",
                    ) { runAfterClose(onToggleHistory) }
                    MoreActionId.ExitSkill -> MoreListRow(R.drawable.sunset_exit, "结束这次聊法") {
                        runAfterClose(onExitSkill)
                    }
                    else -> Unit
                }
            }
        }

        Box(Modifier.padding(top = 10.dp, bottom = 6.dp).fillMaxWidth().height(1.dp).background(c.soft))
        MoreListRow(R.drawable.sunset_delete, "删掉", color = c.rust, strong = true) {
            runAfterClose(onDelete)
        }
    }
}

@Composable
private fun MoreTopTile(
    icon: Int,
    label: String,
    tint: Color,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Column(
        modifier
            .clip(RoundedCornerShape(14.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 58.dp)
            .padding(horizontal = 2.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.Top),
    ) {
        Icon(painterResource(icon), null, Modifier.size(22.dp), tint = tint)
        Say(label, 13.5f, color = tint, lines = 2, line = 18f / 13.5f, align = TextAlign.Center)
    }
}

@Composable
private fun MoreListRow(
    icon: Int,
    label: String,
    color: Color = tones.ink,
    strong: Boolean = false,
    onClick: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 50.dp)
            .padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Icon(painterResource(icon), null, Modifier.size(21.dp), tint = color)
        Say(label, 16f, color = color, strong = strong, lines = 1, line = 22f / 16f)
    }
}
