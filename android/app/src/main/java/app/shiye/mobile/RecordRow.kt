package app.shiye.mobile

import androidx.compose.foundation.layout.*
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
import java.time.Instant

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

/** 行内只提示需要留意的同步状态；正常的待传由标题旁的小状态表达。[warm] 表示画在暖色底上。 */
@Composable
internal fun SyncNotice(sync: RecordSync, warm: Boolean = false) {
    val colors = ShiyePalette
    when (sync) {
        RecordSync.Failed -> RowWarning("同步失败", colors.rust)
        // 冲突是在等用户决定，不是失败。
        RecordSync.Conflict -> RowWarning("冲突待处理", if (warm) colors.rust else colors.orangeText)
        RecordSync.Local -> Text("· 仅本机", fontSize = 12.sp, color = colors.quiet, fontWeight = FontWeight.Medium)
        RecordSync.Pending, RecordSync.Synced -> Unit
    }
}

@Composable
private fun RowWarning(label: String, color: Color) = Row(verticalAlignment = Alignment.CenterVertically,
    horizontalArrangement = Arrangement.spacedBy(3.dp)) {
    Icon(painterResource(R.drawable.shiye_alert), null, Modifier.size(13.dp), tint = color)
    Text(label, fontSize = 12.sp, color = color, fontWeight = FontWeight.Medium)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ItemRow(item: JSONObject, sync: RecordSync, recent: Boolean = false, now: Instant = Instant.now(),
                     paired: Boolean = true,
                     action: () -> Unit) {
    val kind = Kind.from(item.str("type"))
    val colors = ShiyePalette
    val done = item.done()
    val title = item.str("title")
    PressScale(Modifier.fillMaxWidth(), action = action) {
        Row(
            Modifier.fillMaxWidth().padding(vertical = 11.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.Top
        ) {
            TypeTile(kind, done, spoken = item.str("source_type").let { it == "voice" || it == "audio" })
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.Top
                ) {
                    Text(
                        title,
                        Modifier.weight(1f),
                        color = if (done) colors.quiet else colors.ink,
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = if (done) FontWeight.Normal else FontWeight.Medium,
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
                        item.str("audio_id").isNotBlank() -> {
                            val dur = item.optLong("voice_duration")
                            if (dur > 0L) "语音 · ${formatVoiceDuration(dur)}" else "语音录音"
                        }
                        else -> ""
                    }
                }
                if (!done && preview.isNotBlank() && !repeats(title, preview)) {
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
                            Text("· 保存后思考", fontSize = 12.sp, color = colors.amber)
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
                        if (kind == Kind.task) {
                            val due = dueOf(item, now)
                            val tint = if (due.warn) colors.orangeText else if (due.bell) colors.pine else colors.quiet
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                                Text("·", fontSize = 12.sp, color = colors.quiet)
                                if (due.bell) Icon(painterResource(R.drawable.shiye_bell), null, Modifier.size(12.dp), tint = tint)
                                Text(due.text, fontSize = 12.sp, color = tint,
                                    fontWeight = if (due.bell || due.warn) FontWeight.Medium else FontWeight.Normal)
                            }
                        } else {
                            val state = recordState(item, paired)
                            val failed = item.str("extraction_state") == "failed" || item.str("transcript_state") == "failed"
                            if (failed && state.isNotBlank()) RowWarning(state, colors.rust)
                            else if (state.isNotBlank() && state != "仅保存") {
                                Text("· $state", fontSize = 12.sp, fontWeight = FontWeight.Medium,
                                    color = if (state.startsWith("连接后")) colors.quiet else colors.pine)
                            }
                        }
                    }
                    SyncNotice(sync)
                }
            }
        }
    }
}

/** 非待办记录在列表里的处理状态。未连接服务器时只说连接后可以做什么。 */
fun recordState(item: JSONObject, paired: Boolean = true): String = when {
    item.str("extraction_state") == "failed" -> "提取失败"
    item.str("transcript_state") == "failed" -> "转写失败"
    !paired && item.str("audio_id").isNotBlank() && item.str("transcript").isBlank() -> "连接后可转写"
    item.str("audio_id").isNotBlank() && item.str("transcript").isBlank() &&
        item.str("transcript_state") in listOf("", "queued", "running", "pending") -> "转写中…"
    item.str("verdict").isNotBlank() -> item.str("verdict")
    item.str("type") == "article" && item.str("summary").isNotBlank() -> "已提炼"
    !paired && item.str("type") == "article" && item.str("snapshot_id").isBlank() -> "连接后可提炼"
    !paired && item.str("processing_mode") == "think" && item.str("processing_state") in listOf("queued", "running") -> "连接后可思考"
    item.str("processing_mode") == "think" && item.str("processing_state") in listOf("queued", "running") -> "思考中…"
    item.str("type") == "idea" && item.str("processing_state") in listOf("", "idle") -> "仅保存"
    else -> ""
}
