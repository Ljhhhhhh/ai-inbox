package app.shiye.mobile

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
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

@Composable
internal fun SyncNotice(sync: RecordSync) {
    val colors = ShiyePalette
    when (sync) {
        RecordSync.Failed -> RowWarning("同步失败", colors.rust)
        RecordSync.Conflict -> RowWarning("冲突待处理", colors.quiet)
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
                     paired: Boolean = true, discussion: String = "", attention: Boolean = false,
                     onRowAction: ((RecordRowAction) -> Unit)? = null,
                     action: () -> Unit) {
    val kind = Kind.from(item.str("type"))
    val colors = ShiyePalette
    val done = item.done()
    val title = item.str("title")
    val unread = item.unread()
    RecordRowMenu(item, onRowAction) { more ->
        PressScale(Modifier.fillMaxWidth().then(if (unread) Modifier.semantics { stateDescription = "未读" } else Modifier),
            action = action, more = more) {
            Row(
                Modifier.fillMaxWidth().padding(vertical = 11.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.Top
            ) {
                Box {
                    TypeTile(kind, done, spoken = item.str("source_type").let { it == "voice" || it == "audio" },
                        attention = attention)
                    if (unread) Box(Modifier.align(Alignment.TopEnd).size(9.dp).clip(CircleShape).background(colors.pine))
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                title,
                                Modifier.weight(1f),
                                color = if (done) colors.quiet else colors.ink,
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = when {
                                    unread -> FontWeight.SemiBold
                                    done || kind == Kind.article -> FontWeight.Normal
                                    else -> FontWeight.Medium
                                },
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        if (!attention) Row(verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            BookmarkMark(item)
                            Text(displayTime(item.captureTime(), pattern = "HH:mm"), fontSize = 12.sp, color = colors.quiet)
                        }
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
                            fontSize = 14.sp,
                            color = colors.quiet
                        )
                    }
                    FlowRow(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        if (recent && !attention) {
                            Text("已存本机", fontSize = 12.sp, color = colors.green, fontWeight = FontWeight.Medium)
                            if (item.str("processing_mode") == "think") {
                                Text("· 保存后思考", fontSize = 12.sp, color = colors.amber)
                            }
                        } else {
                            when (kind) {
                                Kind.task -> {
                                    val due = dueOf(item, now)
                                    val tint = if (due.warn) colors.orangeText else if (due.bell) colors.pine else colors.quiet
                                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                                        if (due.bell) Icon(painterResource(R.drawable.shiye_bell), null, Modifier.size(12.dp), tint = tint)
                                        Text(due.text, fontSize = 12.sp, color = tint)
                                        if (attention) BookmarkMark(item)
                                    }
                                }
                                Kind.article -> {
                                    Text(item.str("category").ifBlank { Capture.sourceLabel(item.str("source_type")) },
                                        fontSize = 12.sp, color = colors.quiet)
                                    item.readingHighlights(2).forEach { mark ->
                                        Text("· ${mark.str("level_label")}", fontSize = 12.sp,
                                            color = if (mark.assessmentTone() < 0) colors.rust else colors.pine)
                                    }
                                }
                                Kind.note, Kind.idea -> if (discussion.isNotEmpty()) {
                                    Text(discussion, fontSize = 12.sp, color = colors.quiet)
                                }
                            }
                            val state = recordState(item, paired)
                            val failed = item.str("extraction_state") == "failed" || item.str("transcript_state") == "failed" ||
                                item.str("processing_state") == "failed"
                            if (state.isNotBlank()) {
                                if (failed) RowWarning(state, colors.rust)
                                else Text(state, fontSize = 12.sp, color = colors.quiet)
                            }
                        }
                        if (sync == RecordSync.Pending && paired) Text("待同步", fontSize = 12.sp, color = colors.quiet)
                        SyncNotice(sync)
                    }
                }
            }
        }
    }
}

@Composable
internal fun BookmarkMark(item: JSONObject) {
    if (item.optBoolean("bookmarked")) {
        Icon(painterResource(R.drawable.shiye_bookmark_filled), "已加书签", Modifier.size(12.dp), tint = ShiyePalette.pine)
    }
}

@Composable
internal fun RecordRowMenu(item: JSONObject, action: ((RecordRowAction) -> Unit)?,
                           content: @Composable ((() -> Unit)?) -> Unit) {
    var expanded by remember(item.str("id")) { mutableStateOf(false) }
    val colors = ShiyePalette
    Box(Modifier.fillMaxWidth()) {
        content(action?.let { { expanded = true } })
        if (action != null) DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            containerColor = colors.elevated,
            shape = RoundedCornerShape(14.dp)
        ) {
            item.rowActions().forEach { choice ->
                DropdownMenuItem(text = { Text(choice.label, color = colors.ink) }, onClick = {
                    expanded = false
                    action(choice)
                })
            }
        }
    }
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
