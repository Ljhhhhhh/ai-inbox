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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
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
internal fun SyncNotice(sync: RecordSync) {
    val colors = ShiyePalette
    val (label, color) = when (sync) {
        RecordSync.Pending -> "· 待同步" to colors.amber
        RecordSync.Failed -> "· 同步失败" to colors.rust
        RecordSync.Conflict -> "· 冲突待处理" to colors.rust
        RecordSync.Local -> "· 仅本机" to colors.quiet
        RecordSync.Synced -> return // 稳态已同步不刷屏
    }
    Text(label, fontSize = 12.sp, color = color, fontWeight = FontWeight.Medium)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ItemRow(item: JSONObject, sync: RecordSync, recent: Boolean = false, action: () -> Unit) {
    val kind = Kind.from(item.str("type"))
    val colors = ShiyePalette
    val tint = kind.tint(colors)
    PressScale(Modifier.fillMaxWidth(), action = action) {
        Row(
            Modifier.fillMaxWidth().padding(vertical = 11.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.Top
        ) {
            Icon(
                painterResource(kind.icon), kind.label,
                Modifier.size(36.dp)
                    .background(tint.copy(alpha = .12f), RoundedCornerShape(10.dp))
                    .padding(8.dp),
                tint = tint
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.Top
                ) {
                    Text(
                        item.str("title"),
                        Modifier.weight(1f),
                        color = colors.ink,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        displayTime(item.str("created_at"), pattern = "HH:mm"),
                        fontSize = 11.sp,
                        color = colors.quiet
                    )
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
                if (preview.isNotBlank() && preview.trim() != item.str("title").trim() && !preview.trim().startsWith(item.str("title").trim())) {
                    Text(
                        preview,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        fontSize = 13.sp,
                        color = colors.quiet
                    )
                }
                FlowRow(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    if (recent) {
                        Text("已存本机", fontSize = 12.sp, color = colors.green, fontWeight = FontWeight.Medium)
                        if (item.str("processing_mode") == "think") {
                            Text("· 主动思考已开启", fontSize = 12.sp, color = colors.amber)
                        }
                    } else {
                        val source = item.str("source_type")
                        val sourceLabel = when (kind) {
                            Kind.task -> "待办"
                            Kind.article -> Capture.sourceLabel(source)
                            Kind.note, Kind.idea -> {
                                val src = Capture.sourceLabel(source)
                                if (source.isBlank() || source == "text") kind.label else "${kind.label} · $src"
                            }
                        }
                        Text(sourceLabel, fontSize = 12.sp, color = colors.quiet)
                        val state = recordState(item)
                        if (state.isNotBlank() && state != "仅保存") {
                            val stateColor = when {
                                item.str("extraction_state") == "failed" -> colors.rust
                                state in listOf("待确认", "已到期") -> colors.rust
                                state in listOf("已取消", "无日期") -> colors.quiet
                                else -> colors.pine
                            }
                            Text("· $state", fontSize = 12.sp, color = stateColor, fontWeight = FontWeight.Medium)
                        }
                    }
                    SyncNotice(sync)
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
