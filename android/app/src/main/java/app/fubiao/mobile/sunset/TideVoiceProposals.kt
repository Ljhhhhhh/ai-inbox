package app.fubiao.mobile.sunset

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId

internal fun followupVoiceRoute(taskId: String): String = "followup:$taskId"

internal fun KeptRecording.isFollowupFor(taskId: String): Boolean = route == followupVoiceRoute(taskId)

internal fun voiceProposalConflictActive(proposal: JSONObject, reviewedRevision: Long?): Boolean {
    val reason = proposal.str("reason")
    val rev = proposal.optLong("revision", 1L)
    return isVoiceProposalConflictReason(reason) && reviewedRevision != rev
}

internal fun voiceProposalConfirmEnabled(
    proposal: JSONObject,
    now: Instant,
    reviewedRevision: Long?,
): Boolean {
    if (voiceProposalConflictActive(proposal, reviewedRevision)) return true
    val isPendingSync = proposal.str("local_pending_action").isNotBlank()
    val hasPreview = voiceProposalHasServerPreview(proposal)
    val expired = voiceProposalIsExpired(proposal, now)
    return !expired && !isPendingSync && hasPreview
}

internal data class TaskVoiceHints(
    val deadlineNote: String,
    val ambiguousSource: String,
    val ambiguousTimes: List<String>,
    val multipleCount: Int,
) {
    val hasAny: Boolean
        get() = deadlineNote.isNotBlank() || ambiguousTimes.isNotEmpty() || multipleCount > 1
}

internal fun taskVoiceHints(record: JSONObject): TaskVoiceHints {
    val arr = record.optJSONArray("ambiguous_times")
    val times = if (arr == null) emptyList() else (0 until arr.length()).mapNotNull {
        arr.optString(it).trim().takeIf(String::isNotBlank)
    }
    return TaskVoiceHints(
        deadlineNote = record.str("deadline_note").trim(),
        ambiguousSource = record.str("ambiguous_source").trim(),
        ambiguousTimes = times,
        multipleCount = record.optInt("multiple_count", 0),
    )
}

internal fun shouldOfferRevertToIdea(record: JSONObject, outcome: ReminderOutcome): Boolean =
    outcome == ReminderOutcome.Proposed ||
        (outcome == ReminderOutcome.Unscheduled && record.str("type_source") == "auto" && record.str("audio_id").isNotBlank())

/** 第一期语音识别附加提示：多件独立事项、模糊时段与原话交付要求。 */
@Composable
internal fun TaskVoiceExtraHints(
    app: AppState,
    record: JSONObject,
    open: Boolean,
    unscheduled: Boolean,
    modifier: Modifier = Modifier,
) {
    val hints = remember(record) { taskVoiceHints(record) }
    val showAmbiguous = open && unscheduled && hints.ambiguousTimes.isNotEmpty()
    val showMultiple = hints.multipleCount > 1
    val showDeadline = hints.deadlineNote.isNotBlank()
    if (!showAmbiguous && !showMultiple && !showDeadline) return

    val c = tones
    val id = record.str("id")
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (showMultiple) {
            TideNotice(
                Tint.Warn,
                R.drawable.fubiao_bell,
                "发现 ${hints.multipleCount} 件事",
                "这段录音提到多件独立的事，当前保留原话，可以分别记录。",
            )
        }
        if (showAmbiguous) {
            TintCard(Tint.Warn) {
                Say("待确认时段", 13.5f, color = c.rust, strong = true, line = 20f / 13.5f)
                val opts = hints.ambiguousTimes.joinToString(" 或 ")
                val line = if (hints.ambiguousSource.isNotBlank()) {
                    "原话「${hints.ambiguousSource}」可能是 $opts，请点选具体时间。"
                } else {
                    "时间可能是 $opts，请点选具体时间。"
                }
                Say(line, 15f, color = c.ink, line = 22f / 15f)
                TideLink("选具体时间", TideLinkFlush, arrow = true) { app.go("time:$id") }
            }
        }
        if (showDeadline) {
            TintCard(Tint.Field) {
                Say("原话里的交付要求", 12.5f, color = c.teal, strong = true, line = 18f / 12.5f)
                Say("${hints.deadlineNote}交付要求，保留在原话里。", 14.5f, color = c.body, line = 22f / 14.5f)
            }
        }
    }
}

/** 仅展示多事项提示（用于尚未转成待办的语音想法/笔记详情）。 */
@Composable
internal fun VoiceMultipleNotice(record: JSONObject, modifier: Modifier = Modifier) {
    val count = record.optInt("multiple_count", 0)
    if (count <= 1) return
    TideNotice(
        Tint.Warn,
        R.drawable.fubiao_bell,
        "发现 $count 件事",
        "这段录音提到多件独立的事，当前保留原话，可以分别记录。",
        modifier = modifier,
    )
}

/** 第二期已确认的语音补充说明列表（支持跳转回听来源录音）。 */
@Composable
internal fun VoiceSupplementsSection(
    app: AppState,
    record: JSONObject,
    modifier: Modifier = Modifier,
) {
    val supplements = remember(record) { record.objects("supplements") }
    if (supplements.isEmpty()) return
    val c = tones
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        supplements.forEach { supp ->
            val srcId = supp.str("source_item_id")
            val text = supp.str("text").trim()
            val created = displayTime(supp.str("created_at"))
            val canOpenSource = srcId.isNotBlank() && app.record(srcId)?.str("deleted_at")?.isBlank() == true
            TintCard(Tint.Mint) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Heading("语音补充", color = c.teal)
                    if (created.isNotBlank()) Say(created, 12.5f, color = c.sub, line = 18f / 12.5f)
                }
                if (text.isNotBlank()) Words(text)
                if (canOpenSource) {
                    TideLink("回听补充录音", TideLinkFlush, arrow = true) { app.go("detail:$srcId") }
                }
            }
        }
    }
}

/** 待办详情里没存成的补充录音：保留在本机，支持回听、重试保存或明确放弃。 */
@Composable
internal fun PendingFollowupVoiceCard(
    app: AppState,
    taskId: String,
    modifier: Modifier = Modifier,
) {
    val scope = rememberCoroutineScope()
    val player = rememberRecordingPlayer(app.recorder.recording)
    var items by remember(taskId) { mutableStateOf<List<KeptRecording>>(emptyList()) }
    var retryingId by remember(taskId) { mutableStateOf("") }
    var discard by remember(taskId) { mutableStateOf<KeptRecording?>(null) }

    suspend fun reload() {
        items = app.pendingRecordings().filter { it.isFollowupFor(taskId) }
    }

    LaunchedEffect(taskId, app.data.revision, app.returned, app.receipt) { reload() }
    if (items.isEmpty()) return

    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        items.forEach { voice ->
            key(voice.id) {
                TintCard(Tint.Error, Modifier.semantics { liveRegion = LiveRegionMode.Polite }) {
                    Say("有一段补充录音没存成", 15.5f, color = tones.rust, strong = true, line = 22f / 15.5f)
                    Say("录音还留在这台手机上，可以回听或重试保存。", 13.5f, color = tones.sub, line = 20f / 13.5f)
                    CompactVoicePlayer(
                        state = player.stateFor(voice.id, voice.durationMs),
                        onToggle = {
                            player.toggle(voice.id, voice.durationMs) {
                                withContext(Dispatchers.IO) {
                                    val local = app.store.audio(voice.id)
                                    if (local.isFile && local.length() > 0L) local
                                    else resolveRecordingFile(app, voice.id)
                                }
                            }
                        },
                        caption = "补充录音",
                        modifier = Modifier.padding(top = 4.dp),
                    )
                    ActRow {
                        TideSoft("再试一次", enabled = retryingId.isBlank() && !app.recorder.recording) {
                            if (retryingId.isNotBlank()) return@TideSoft
                            retryingId = voice.id
                            scope.launch {
                                try {
                                    app.keepFollowupVoice(taskId, voice.id, voice.durationMs)
                                        .onSuccess { newId ->
                                            reload()
                                            app.say("录音已存本机，识别后给你核对", act = null)
                                            app.go("detail:$newId")
                                        }
                                        .onFailure { err ->
                                            app.warn(err.message ?: "录音暂未保存，请重试。")
                                            reload()
                                        }
                                } finally {
                                    retryingId = ""
                                }
                            }
                        }
                        TideLink("不要了", color = tones.sub, enabled = retryingId.isBlank()) {
                            discard = voice
                        }
                    }
                }
            }
        }
    }

    discard?.let { voice ->
        TideSheet("放弃这段补充录音？", { discard = null }) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Say("时长", 15f, color = tones.sub)
                Num(formatVoiceDuration(voice.durationMs), 15f, color = tones.sub)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                TideSoft("继续留着", Modifier.weight(1f)) { discard = null }
                TideLink("放弃录音", Modifier.weight(1f), color = tones.rust) {
                    discard = null
                    if (player.state.audioId == voice.id) player.stop()
                    scope.launch {
                        app.forgetRecording(voice.id)
                        reload()
                    }
                }
            }
        }
    }
}

/**
 * 浮标版语音后续维护建议卡片（复用 main 里的判断与请求构造，严禁单边圆角边框）。
 * 覆盖：多候选先选一件、未匹配手动选择/只留录音、唯一目标变更预览与确认、冲突重新核对仅看预览不提交。
 */
@Composable
internal fun TideVoiceProposalSection(
    app: AppState,
    record: JSONObject,
    modifier: Modifier = Modifier,
) {
    val proposals = remember(record) { record.objects("voice_proposals").filter { it.str("status") == "pending" } }
    if (proposals.isEmpty()) return

    val c = tones
    val sourceId = record.str("id")
    val now = rememberNow()
    val scope = rememberCoroutineScope()

    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        proposals.forEach { p ->
            key(p.str("id")) {
                val proposalId = p.str("id")
                val targetId = p.str("target_item_id")
                val action = p.str("action")
                val candidates = p.objects("candidate_targets")
                val before = p.optJSONObject("before_state") ?: JSONObject()
                val after = p.optJSONObject("after_state") ?: JSONObject()
                val reason = p.str("reason")
                val rev = p.optLong("revision", 1L)
                var reviewedRevision by remember(proposalId) { mutableStateOf<Long?>(null) }
                val pendingAction = p.str("local_pending_action")
                val isPendingSync = pendingAction.isNotBlank()
                val hasServerPreview = voiceProposalHasServerPreview(p)
                val isConflict = voiceProposalConflictActive(p, reviewedRevision)
                val targetRecord = targetId.takeIf { it.isNotBlank() }?.let { app.record(it) }
                val targetTitle = targetRecord?.str("title")?.ifBlank { "原待办" } ?: "原待办"
                val manualChoices = remember(targetId, candidates, app.data.revision, sourceId) {
                    if (targetId.isBlank() && candidates.isEmpty()) {
                        app.data.alive.filter { it.openTask() && it.str("id") != sourceId }.take(8)
                    } else emptyList()
                }

                if (targetId.isBlank()) {
                    // 状态 01：多个候选先选一件，或未匹配时手动选择 / 只留录音
                    TintCard(Tint.Field) {
                        Say(
                            if (candidates.isNotEmpty()) "想改哪一件？" else "没有找到匹配待办",
                            18f,
                            color = c.ink,
                            strong = true,
                            line = 26f / 18f,
                        )
                        Say(
                            when {
                                candidates.isNotEmpty() -> "找到 ${candidates.size} 件相关待办"
                                manualChoices.isNotEmpty() -> "可手动选择一件待办，或只保留录音"
                                else -> "当前没有未完成的待办，这段录音已保留。"
                            },
                            13.5f,
                            color = c.sub,
                            line = 20f / 13.5f,
                        )
                        if (isPendingSync) {
                            Say("正在获取目标预览…", 13.5f, color = c.rust, strong = true, line = 20f / 13.5f)
                        }
                        if (candidates.isNotEmpty()) {
                            Column(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(top = 4.dp)
                                    .clip(RoundedCornerShape(16.dp))
                                    .background(c.raised)
                                    .border(BorderStroke(1.dp, c.stroke), RoundedCornerShape(16.dp))
                            ) {
                                candidates.forEachIndexed { index, cand ->
                                    val cid = cand.str("item_id")
                                    val timeText = instantOf(cand.str("reminder_at"))?.let {
                                        TodoTime.headline(it, now, ZoneId.systemDefault())
                                    } ?: "没定时间"
                                    TideRow(
                                        label = cand.str("title").ifBlank { "未命名待办" },
                                        value = timeText,
                                        divider = index != 0,
                                        enabled = !isPendingSync,
                                        act = {
                                            scope.launch {
                                                app.selectVoiceProposalTarget(sourceId, proposalId, cid, rev)
                                                    .onFailure { app.warn(it.message ?: "没能保存选择，请重试。") }
                                            }
                                        },
                                    )
                                }
                            }
                        } else if (manualChoices.isNotEmpty()) {
                            Column(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(top = 4.dp)
                                    .clip(RoundedCornerShape(16.dp))
                                    .background(c.raised)
                                    .border(BorderStroke(1.dp, c.stroke), RoundedCornerShape(16.dp))
                            ) {
                                manualChoices.forEachIndexed { index, choice ->
                                    val cid = choice.str("id")
                                    val timeText = instantOf(choice.str("remind_at"))?.let {
                                        TodoTime.headline(it, now, recordZone(choice))
                                    } ?: "没定时间"
                                    TideRow(
                                        label = choice.str("title").ifBlank { "未命名待办" },
                                        value = timeText,
                                        divider = index != 0,
                                        enabled = !isPendingSync,
                                        act = {
                                            scope.launch {
                                                app.selectVoiceProposalTarget(sourceId, proposalId, cid, rev)
                                                    .onFailure { app.warn(it.message ?: "没能保存选择，请重试。") }
                                            }
                                        },
                                    )
                                }
                            }
                        }
                        TideLink(
                            label = if (candidates.isNotEmpty() || manualChoices.isNotEmpty()) "都不是，只留录音" else "只留录音",
                            modifier = TideLinkFlush,
                            enabled = !isPendingSync,
                            color = c.sub,
                        ) {
                            scope.launch {
                                app.rejectVoiceProposal(sourceId, proposalId, "都不是，只留录音")
                                    .onFailure { app.warn(it.message ?: "没能保存决定，请重试。") }
                            }
                        }
                    }
                } else {
                    // 状态 02 / 03 / 04：已选目标，展示变更预览、冲突提示与确认/拒绝操作
                    val actionLabel = voiceProposalActionLabel(action)
                    val confirmLabel = voiceProposalConfirmLabel(action)
                    val rejectLabel = voiceProposalRejectLabel(action)
                    val zone = voiceProposalZone(p, record)
                    val beforeAt = instantOf(before.str("remind_at"))?.let { TodoTime.headline(it, now, zone) }
                    val afterAt = instantOf(after.str("remind_at"))?.let { TodoTime.headline(it, now, zone) }
                    val expired = voiceProposalIsExpired(p, now)
                    val confirmEnabled = voiceProposalConfirmEnabled(p, now, reviewedRevision)

                    TintCard(if (isConflict) Tint.Warn else Tint.Field) {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Box(
                                    Modifier
                                        .size(7.dp)
                                        .clip(CircleShape)
                                        .background(if (isConflict) c.rust else c.teal)
                                )
                                Say(
                                    if (isConflict) "信息有变" else actionLabel,
                                    13.5f,
                                    color = if (isConflict) c.rust else c.teal,
                                    strong = true,
                                    line = 20f / 13.5f,
                                )
                            }
                            TideLink("查看原待办", arrow = true) { app.go("detail:$targetId") }
                        }

                        // 目标待办摘要卡（四边统一描边，无单边色条）
                        Column(
                            Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(c.raised)
                                .border(BorderStroke(1.dp, c.stroke), RoundedCornerShape(14.dp))
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Words(targetTitle, 17f, color = c.ink, medium = true, line = 24f / 17f)
                            if (isConflict && reason.isNotBlank()) {
                                Say(reason, 13.5f, color = c.rust, line = 20f / 13.5f)
                            } else if (before.str("deadline_note").isNotBlank()) {
                                Say("交付要求：${before.str("deadline_note")}", 13.5f, color = c.sub, line = 20f / 13.5f)
                            }
                        }

                        // 变更预览
                        when (action) {
                            "reschedule", "confirm_reminder" -> {
                                val diff = if (beforeAt != null && afterAt != null) "$beforeAt  →  $afterAt"
                                    else afterAt ?: "需要重新选时间"
                                Words(
                                    diff,
                                    19f,
                                    Modifier.padding(top = 2.dp),
                                    color = if (isConflict) c.rust else c.ink,
                                    medium = true,
                                    line = 26f / 19f,
                                )
                                Say(
                                    when {
                                        isConflict -> "请核对最新时间，再决定要不要改。"
                                        beforeAt != null -> "确认前仍按原时间提醒。"
                                        else -> "确认后才会建立提醒安排。"
                                    },
                                    13.5f,
                                    color = c.sub,
                                    line = 20f / 13.5f,
                                )
                            }
                            "cancel_reminder" -> Say("取消 ${beforeAt ?: "当前"} 的提醒，待办仍保留。", 15f, color = c.ink, line = 22f / 15f)
                            "complete" -> Say("完成后将撤销关联提醒，原录音和补充会保留。", 15f, color = c.ink, line = 22f / 15f)
                            "pause" -> Say("暂停后停止关联提醒，需要时可重新打开。", 15f, color = c.ink, line = 22f / 15f)
                            "drop" -> Say("放弃后将撤销关联提醒，原记录仍保留。", 15f, color = c.ink, line = 22f / 15f)
                            "reopen" -> Say("改为待完成，旧提醒不会自动恢复。", 15f, color = c.ink, line = 22f / 15f)
                            "append_note" -> Say("追加：${after.str("note_text").ifBlank { p.str("excerpt") }}", 15f, color = c.ink, line = 22f / 15f)
                        }

                        // 状态说明
                        if (isPendingSync) {
                            Say(
                                voiceProposalPendingHint(pendingAction),
                                13.5f,
                                Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                                color = c.rust,
                                strong = true,
                                line = 20f / 13.5f,
                            )
                        } else if (!hasServerPreview) {
                            Say("等待服务器预览后再确认。", 13.5f, color = c.sub, line = 20f / 13.5f)
                        } else if (expired) {
                            Say("这个时间已过，请先在原待办里换个时间。", 13.5f, color = c.rust, strong = true, line = 20f / 13.5f)
                        }

                        Spacer(Modifier.height(2.dp))
                        TidePair(
                            secondary = if (isConflict) "保留最新" else rejectLabel,
                            primary = if (isConflict) "重新核对" else confirmLabel,
                            onSecondary = {
                                scope.launch {
                                    app.rejectVoiceProposal(sourceId, proposalId, if (isConflict) "保留最新" else rejectLabel)
                                        .onFailure { app.warn(it.message ?: "没能保存决定，请重试。") }
                                }
                            },
                            onPrimary = {
                                if (isConflict) {
                                    // 冲突态「重新核对」只展开最新预览，不提交；用户再次明确确认才写入
                                    reviewedRevision = rev
                                } else {
                                    scope.launch {
                                        app.applyVoiceProposal(sourceId, proposalId, targetId, p, zone.id)
                                            .onFailure { app.warn(it.message ?: "没能保存确认，请重试。") }
                                    }
                                }
                            },
                            enabled = confirmEnabled,
                            secondaryEnabled = !isPendingSync,
                        )
                    }
                }
            }
        }
    }
}
