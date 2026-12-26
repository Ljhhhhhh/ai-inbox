package app.fubiao.mobile

import androidx.compose.foundation.layout.*
import org.json.JSONObject

internal val Kind.icon get() = when (this) {
    Kind.task -> R.drawable.fubiao_task
    Kind.idea -> R.drawable.fubiao_idea
    Kind.article -> R.drawable.fubiao_book
    Kind.note -> R.drawable.fubiao_note
}

internal fun Kind.tint(colors: FubiaoColors) = when (this) {
    Kind.task -> colors.blue
    Kind.idea -> colors.amber
    Kind.article -> colors.green
    Kind.note -> colors.violet
}

internal enum class RecordSync { Pending, Failed, Synced, Local, Conflict }

internal fun recordSync(item: JSONObject, operations: List<Pending>, conflict: Boolean = false) = when {
    conflict -> RecordSync.Conflict
    operations.any { it.error.isNotBlank() } -> RecordSync.Failed
    operations.isNotEmpty() -> RecordSync.Pending
    item.optLong("version") > 0 -> RecordSync.Synced
    else -> RecordSync.Local
}

fun recordState(item: JSONObject, paired: Boolean = true): String = when {
    item.str("extraction_state") == "failed" -> "提取失败"
    item.str("transcript_state") == "failed" -> "转写失败"
    !paired && item.str("audio_id").isNotBlank() && item.str("transcript").isBlank() -> "连接后可转写"
    item.str("audio_id").isNotBlank() && item.str("transcript").isBlank() &&
        item.str("transcript_state") in listOf("", "queued", "running", "pending") -> "转写中…"
    !paired && item.str("type") == "article" && item.str("snapshot_id").isBlank() -> "连接后可提炼"
    !paired && item.str("type") != "article" && item.str("processing_mode") == "think" && item.str("processing_state") in listOf("queued", "running", "retrying") -> "连接后可思考"
    item.str("type") != "article" && item.str("processing_mode") == "think" && item.str("processing_state") in listOf("queued", "running", "retrying") -> "思考中…"
    item.str("processing_state") == "failed" -> "处理失败"
    item.str("type") == "article" && item.str("processing_state") == "queued" -> "待提炼"
    item.str("type") == "article" && item.str("processing_state") in listOf("running", "retrying") -> "提炼中…"
    else -> ""
}
