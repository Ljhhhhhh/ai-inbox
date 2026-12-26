package app.fubiao.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId

/**
 * 判断建议是否处于真正的版本/状态冲突态，避免把一般提示当冲突。
 */
internal fun isVoiceProposalConflictReason(reason: String): Boolean {
    if (reason.isBlank()) return false
    return reason.contains("另一台设备") ||
        reason.contains("目标待办已完成或放弃") ||
        reason.contains("来源正文已修改或清空") ||
        reason.contains("来源转写已更新") ||
        reason.contains("版本冲突") ||
        reason.contains("建议或目标待办")
}

internal fun voiceProposalActionLabel(action: String): String = when (action) {
    "reschedule" -> "改提醒时间"
    "confirm_reminder" -> "确认提醒"
    "cancel_reminder" -> "取消提醒"
    "complete" -> "确认进度"
    "pause" -> "暂停待办"
    "drop" -> "放弃待办"
    "reopen" -> "重新打开"
    "append_note" -> "追加说明"
    else -> "待确认改动"
}

internal fun voiceProposalConfirmLabel(action: String): String = when (action) {
    "reschedule" -> "确认改期"
    "confirm_reminder" -> "确认提醒"
    "cancel_reminder" -> "取消提醒"
    "complete" -> "标为完成"
    "pause" -> "暂停待办"
    "drop" -> "确认放弃"
    "reopen" -> "重新打开"
    "append_note" -> "追加说明"
    else -> "确认应用"
}

internal fun voiceProposalRejectLabel(action: String): String = when (action) {
    "complete" -> "还没做完"
    else -> "保持原样"
}

internal fun voiceProposalHasServerPreview(proposal: JSONObject): Boolean =
    proposal.optJSONObject("before_state") != null && proposal.optLong("target_version", 0L) > 0L

internal fun voiceProposalIsExpired(proposal: JSONObject, now: Instant): Boolean {
    val action = proposal.str("action")
    if (action !in listOf("reschedule", "confirm_reminder")) return false
    val after = proposal.optJSONObject("after_state") ?: JSONObject()
    return instantOf(after.str("remind_at"))?.let { !it.isAfter(now) } ?: proposal.optBoolean("needs_time_input")
}

internal fun voiceProposalPendingHint(pendingAction: String): String = when (pendingAction) {
    "apply" -> "已保存意图，待同步（旧提醒可能仍会响起）。"
    "select" -> "正在获取最新预览，确认暂不可用。"
    else -> "正在同步拒绝决定…"
}

internal fun voiceProposalZone(proposal: JSONObject, record: JSONObject): ZoneId {
    val before = proposal.optJSONObject("before_state") ?: JSONObject()
    val after = proposal.optJSONObject("after_state") ?: JSONObject()
    return TodoTime.zone(after.str("timezone").ifBlank { before.str("timezone").ifBlank { record.str("timezone") } })
}

internal fun voiceProposalSelectBody(targetId: String, expectedRevision: Long): JSONObject = json(
    "target_item_id" to targetId,
    "expected_proposal_revision" to expectedRevision
)

internal fun voiceProposalApplyBody(
    proposal: JSONObject,
    targetId: String,
    zoneId: String
): JSONObject {
    val after = proposal.optJSONObject("after_state") ?: JSONObject()
    return json(
        "base_target_version" to proposal.optLong("target_version", 1),
        "base_reminder_version" to proposal.optLong("reminder_version", 0),
        "target_item_id" to targetId,
        "proposal_revision" to proposal.optLong("revision", 1L),
        "source_revision" to proposal.optLong("source_revision", 0L),
        "remind_at" to after.str("remind_at").ifBlank { null },
        "timezone" to zoneId
    )
}

internal fun voiceProposalRejectBody(reason: String): JSONObject = json("reason" to reason)
