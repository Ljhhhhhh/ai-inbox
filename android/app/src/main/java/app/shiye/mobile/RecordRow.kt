package app.shiye.mobile

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.json.JSONObject

internal val Kind.icon get() = when (this) {
    Kind.task -> R.drawable.shiye_task
    Kind.idea -> R.drawable.shiye_idea
    Kind.article -> R.drawable.shiye_book
    Kind.note -> R.drawable.shiye_note
}

internal fun Kind.tint(colors: ShiyeColors) = when (this) {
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

@Composable
private fun Status(icon: Int, label: String, color: Color = ShiyePalette.quiet) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Icon(painterResource(icon), null, Modifier.size(16.dp), tint = color)
        Text(label, style = MaterialTheme.typography.bodySmall, color = color)
    }
}

@Composable
private fun SyncStatus(sync: RecordSync) {
    val colors = ShiyePalette
    when (sync) {
        RecordSync.Pending -> Status(R.drawable.shiye_cloud_upload, "待同步", colors.amber)
        RecordSync.Failed -> Status(R.drawable.shiye_cloud_alert, "同步失败", colors.rust)
        RecordSync.Synced -> Status(R.drawable.shiye_cloud_done, "已同步", colors.green)
        RecordSync.Conflict -> Status(R.drawable.shiye_alert, "冲突待处理", colors.rust)
        RecordSync.Local -> Status(R.drawable.shiye_device, "仅本机")
    }
}

@Composable
private fun RecordStatus(item: JSONObject, kind: Kind) {
    val state = recordState(item)
    val colors = ShiyePalette
    when {
        state.isBlank() -> Unit
        kind == Kind.task && item.str("reminder_state") == "completed" -> Status(R.drawable.shiye_task, state, colors.green)
        kind == Kind.task -> Status(R.drawable.shiye_calendar, state, when (state) {
            "待确认", "已到期" -> colors.rust
            "已取消", "无日期" -> colors.quiet
            else -> colors.blue
        })
        item.str("extraction_state") == "failed" -> Status(R.drawable.shiye_alert, state, colors.rust)
        item.str("verdict").isBlank() -> Status(R.drawable.shiye_bookmark, state)
        else -> Status(R.drawable.shiye_book, state, colors.green)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ItemRow(item: JSONObject, sync: RecordSync, recent: Boolean = false, action: () -> Unit) {
    val kind = Kind.from(item.str("type"))
    val colors = ShiyePalette
    val tint = kind.tint(colors)
    PressScale(Modifier.fillMaxWidth(), action = action) {
        Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Icon(painterResource(kind.icon), kind.label, Modifier.size(40.dp)
                .background(tint.copy(alpha = .12f), RoundedCornerShape(13.dp)).padding(9.dp), tint = tint)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top) {
                    Text(item.str("title"), Modifier.weight(1f), color = colors.pine, style = MaterialTheme.typography.titleMedium)
                    Meta(displayTime(item.str("created_at"), pattern = "HH:mm"))
                }
                val rawPreview = item.str("summary").ifBlank { item.str("body_text").ifBlank { item.str("original_text") } }
                val preview = rawPreview.ifBlank {
                    val atts = item.objects("attachments").filter { it.str("kind") != "audio" }
                    val imgs = atts.count { it.str("kind") == "image" }
                    val files = atts.count { it.str("kind") == "file" }
                    when {
                        imgs > 0 && files > 0 -> "图片 ×$imgs · 文件 ×$files"
                        imgs > 0 -> if (imgs == 1) "图片附件" else "图片 ×$imgs"
                        files > 0 -> if (files == 1) atts.first { it.str("kind") == "file" }.str("filename") else "文件 ×$files"
                        else -> ""
                    }
                }
                if (preview.isNotBlank() && preview.trim() != item.str("title")) {
                    Text(preview, maxLines = 2, overflow = TextOverflow.Ellipsis, color = colors.quiet)
                }
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (recent) {
                        Status(R.drawable.shiye_check, "已存本机", colors.green)
                        if (item.str("processing_mode") == "think") Status(R.drawable.shiye_idea, "主动思考已开启", colors.amber)
                    } else {
                        val source = item.str("source_type")
                        val icon = when (source) {
                            "voice", "audio" -> R.drawable.shiye_mic
                            "wechat", "github", "x", "web" -> R.drawable.shiye_link
                            else -> R.drawable.shiye_text
                        }
                        Status(icon, Capture.sourceLabel(source))
                        RecordStatus(item, kind)
                    }
                    SyncStatus(sync)
                }
            }
        }
    }
    Line()
}

fun recordState(item: JSONObject): String = when {
    item.str("type") == "task" -> when (item.str("reminder_state")) {
        "proposed" -> "待确认"
        "completed" -> "已完成"
        "cancelled" -> "已取消"
        "scheduled" -> if ((epoch(item.str("remind_at")) ?: Long.MAX_VALUE) <= System.currentTimeMillis()) "已到期" else displayTime(item.str("remind_at"), item.str("timezone"))
        else -> "无日期"
    }
    item.str("extraction_state") == "failed" -> "提取失败"
    item.str("verdict").isNotBlank() -> item.str("verdict")
    item.str("type") == "idea" && item.str("processing_state") in listOf("", "idle") -> "仅保存"
    else -> ""
}
