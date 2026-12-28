package app.fubiao.mobile.sunset

import android.graphics.Bitmap
import android.util.LruCache
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layoutId
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import app.fubiao.mobile.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import kotlin.math.max

/** 右上角简短时间：今天只写钟点，其余写「昨天」或日期。 */
internal fun homeRowShortTime(record: JSONObject, now: Instant, zone: ZoneId): String {
    val at = instantOf(record.captureTime()) ?: return ""
    val day = at.atZone(zone).toLocalDate()
    val today = now.atZone(zone).toLocalDate()
    return when {
        day == today -> TodoTime.format(at, zone, "HH:mm")
        day == today.minusDays(1) -> "昨天"
        day.year == today.year -> "${day.monthValue}月${day.dayOfMonth}日"
        else -> "${day.year}年${day.monthValue}月${day.dayOfMonth}日"
    }
}

/** 海面那条落进列表后右上角的钟点：已定的提醒时间，或建议时间。 */
internal fun homeSeaRowTime(record: JSONObject, zone: ZoneId): String {
    val field = if (record.str("reminder_state") == "proposed") "proposed_at" else "remind_at"
    val at = instantOf(record.str(field)) ?: return ""
    return TodoTime.format(at, effectiveRecordZone(record, zone), "HH:mm")
}

private fun String.isClockTime(): Boolean =
    length == 5 && this[2] == ':' && this[0].isDigit() && this[1].isDigit() && this[3].isDigit() && this[4].isDigit()

private val LeadingCaptureStamp = Regex("""^(?:\d{4}年)?\d{1,2}月\d{1,2}日 \d{2}:\d{2}(?: · |，)?""")

/** 浮标行右上角已展示简短时间，非待办行的 meta 去掉开头重复的采集时间，只保留真实状态。 */
internal fun voiceShowsMetaInSecondLine(
    hasVoice: Boolean,
    hasPlaybackError: Boolean,
    excerpt: String,
    displayMeta: String,
): Boolean = hasVoice && !hasPlaybackError && excerpt.isBlank() && displayMeta.isNotBlank()

internal fun stripCaptureStampForRow(kind: Kind, metaText: String): String =
    if (kind == Kind.task) metaText else LeadingCaptureStamp.replaceFirst(metaText, "").trim()

/** 命中的关键词用松绿加粗，不垫底色。 */
internal fun highlightText(text: String, query: String, color: Color): AnnotatedString = buildAnnotatedString {
    append(text)
    if (query.isNotBlank()) {
        matchRanges(text, query).forEach {
            addStyle(SpanStyle(color = color, fontWeight = FontWeight.Bold), it.first, it.last + 1)
        }
    }
}

/**
 * 浮标列表行（首页与搜索页共用）。
 * 左 44 底板（x = 20 dp），右列自 20 + 44 + 12 = 76 dp 起排三行：
 * 1. 标题（最多两行；大字搜索可翻倍）+ 右上角时间
 * 2. 提要一句（一行截断；待办无提要写时间状态；录音写时长或当前播放进度）
 * 3. 第三行（有才显示）：文章并成一行（未读、分类、六维刻条、一个最要紧的判断，放不下时先省分类，读屏仍念全部）；想法续想线索；文件名；同步/思考状态
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HomeRecordRow(
    row: ListRowModel,
    record: JSONObject?,
    app: AppState,
    shortTime: String,
    canComplete: Boolean = false,
    canReopen: Boolean = false,
    canConfirm: Boolean = false,
    showDivider: Boolean = true,
    modifier: Modifier = Modifier,
    justLanded: Boolean = false,
    highlightQuery: String = "",
    lineMultiplier: Int = 1,
    excerptMaxLines: Int = lineMultiplier,
    playback: PlaybackState? = null,
    onTogglePlay: (() -> Unit)? = null,
    seaRow: SeaRowSlot? = null,
    seaRowHidden: () -> Boolean = { false },
    onOpen: () -> Unit,
    onComplete: () -> Unit = {},
    onReopen: () -> Unit = {},
    onConfirmTime: () -> Unit = {},
    onMore: ((Rect?) -> Unit)? = null,
) {
    val c = tones
    val id = row.id
    val kind = row.kind
    val done = row.done
    val audioId = record?.str("audio_id").orEmpty()
    val hasVoice = audioId.isNotBlank()
    val isPlaying = playback?.status == PlaybackStatus.Playing
    val isPaused = playback?.status == PlaybackStatus.Paused
    val showPlayProgress = isPlaying || isPaused

    // 仅刚落定的新行才分配 Animatable 与图层，普通滚动行保持零动画与零离屏图层开销。
    val landingModifier = if (justLanded) {
        val entrance = remember(id) { Animatable(0f) }
        LaunchedEffect(id) {
            if (motionOff()) {
                entrance.snapTo(1f)
            } else {
                delay(TideMotion.FlyGlideEndMs - TideMotion.FlyRowsShiftStartMs.toLong())
                entrance.animateTo(1f, tween(140, easing = EaseOut))
            }
        }
        Modifier.graphicsLayer { alpha = entrance.value }
    } else Modifier

    val tileAction: (() -> Unit)? = when {
        hasVoice && onTogglePlay != null -> onTogglePlay
        canComplete -> onComplete
        canReopen -> onReopen
        else -> null
    }
    val tileLabel: String? = when {
        hasVoice && onTogglePlay != null -> if (isPlaying) "暂停录音" else "播放录音"
        canComplete -> "标为完成"
        canReopen -> "重新打开"
        else -> null
    }
    val titleColor = if (done || row.isReadArticle) c.sub else c.ink
    val titleWeight = if (done || row.isReadArticle) FontWeight.Medium else FontWeight.SemiBold

    // 浮标行右上角已展示简短时间，非待办行去掉开头重复的采集时间戳，仅保留真实状态与错误。
    val displayMeta = remember(kind, row.meta.text) { stripCaptureStampForRow(kind, row.meta.text) }
    // 第二行决定是否已展示 meta，避免第三行重复。
    val hasPlaybackError = playback?.status == PlaybackStatus.Unavailable && playback.error.isNotBlank()
    val taskStatusInSecondLine = kind == Kind.task && row.excerpt.isBlank() && displayMeta.isNotBlank()
    val voiceMetaInSecondLine = voiceShowsMetaInSecondLine(hasVoice, hasPlaybackError, row.excerpt, displayMeta)
    val fallbackMetaInSecondLine = !hasVoice && row.excerpt.isBlank() && !taskStatusInSecondLine && displayMeta.isNotBlank()
    val needsThirdRowTaskMeta = kind == Kind.task && !taskStatusInSecondLine && (displayMeta.isNotBlank() || canConfirm)
    val needsThirdRowAlert = !taskStatusInSecondLine && !fallbackMetaInSecondLine && !voiceMetaInSecondLine &&
        row.meta.attention && displayMeta.isNotBlank()
    val hasArticleThirdRow = row.unread || row.category.isNotBlank() || row.judgements.isNotEmpty()
    val hasExtraThirdRow = row.ideaTrail.isNotBlank() ||
        row.firstFileName.isNotBlank() ||
        row.discussionRounds > 0 ||
        row.isThinking ||
        row.localOnly ||
        row.pendingVoiceProposalCount > 0 ||
        needsThirdRowTaskMeta ||
        needsThirdRowAlert

    // 海面那条飞行时，底板、标题、时间由飞行层画。
    val flown = if (seaRow == null) Modifier else Modifier.graphicsLayer { alpha = if (seaRowHidden()) 0f else 1f }
    // 长按记录行在根视图里的位置，只写进数组引用，滚动途中零重组。
    val anchorRef = remember { arrayOfNulls<Rect>(1) }

    Column(modifier.fillMaxWidth().then(landingModifier)) {
        Box(
            Modifier
                .fillMaxWidth()
                .onGloballyPositioned { anchorRef[0] = it.boundsInRoot() }
                .tideClick(role = Role.Button, onLong = onMore?.let { cb -> { cb(anchorRef[0]) } }, action = onOpen)
                .defaultMinSize(minHeight = 64.dp)
                .semantics(mergeDescendants = true) {
                    contentDescription = row.accessibility
                    val actions = buildList {
                        if (hasVoice && onTogglePlay != null) {
                            add(CustomAccessibilityAction(if (isPlaying) "暂停录音" else "播放录音") { onTogglePlay(); true })
                        }
                        if (canComplete) add(CustomAccessibilityAction("做完了") { onComplete(); true })
                        if (canReopen) add(CustomAccessibilityAction("重新打开") { onReopen(); true })
                        if (canConfirm) add(CustomAccessibilityAction("确认提醒时间") { onConfirmTime(); true })
                        if (onMore != null) add(CustomAccessibilityAction("更多操作") { onMore(anchorRef[0]); true })
                    }
                    if (actions.isNotEmpty()) customActions = actions
                }
        ) {
            // 左侧 44×44 底板：可点击时 KindTile 外扩 2 dp 保证 48 dp 点按区，视觉仍精确对齐 x = 20 dp。
            val tileStart = if (tileAction != null) 18.dp else 20.dp
            val tileTop = if (tileAction != null) 9.dp else 11.dp
            KindTile(
                kind = kind,
                modifier = Modifier
                    .padding(start = tileStart, top = tileTop)
                    .then(seaRow?.tileModifier ?: Modifier)
                    .then(flown)
                    .clearAndSetSemantics {},
                done = done || row.taskState == TaskVisualState.Cancelled,
                due = row.taskState == TaskVisualState.Overdue,
                voice = hasVoice,
                playing = isPlaying,
                progress = if (showPlayProgress) ({ playback!!.progress }) else null,
                label = tileLabel,
                size = 44.dp,
                act = tileAction,
                photo = if (row.thumbAttachmentId.isNotBlank() && !hasVoice) {
                    {
                        TilePhoto(
                            attachmentId = row.thumbAttachmentId,
                            imageCount = row.imageCount,
                            store = app.store,
                            network = app.network,
                            canFetchRemote = app.data.paired && app.online,
                        )
                    }
                } else null,
            )

            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(start = 76.dp, end = 20.dp, top = 11.dp, bottom = 11.dp),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                // 第一行：标题（最多两行；大字搜索可翻倍）+ 右上角时间
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    val titleStyle = sayStyle(16f, titleColor, line = 23f / 16f).copy(fontWeight = titleWeight)
                    if (highlightQuery.isNotBlank()) {
                        val annotatedTitle = remember(row.title, highlightQuery, c.teal) {
                            highlightText(row.title, highlightQuery, c.teal)
                        }
                        Text(
                            text = annotatedTitle,
                            modifier = Modifier.weight(1f),
                            style = titleStyle,
                            maxLines = 2 * lineMultiplier,
                            overflow = TextOverflow.Ellipsis,
                            textDecoration = if (done) TextDecoration.LineThrough else null,
                        )
                    } else {
                        Text(
                            text = row.title,
                            modifier = Modifier.weight(1f).then(seaRow?.titleModifier ?: Modifier).then(flown),
                            style = titleStyle,
                            maxLines = 2 * lineMultiplier,
                            overflow = TextOverflow.Ellipsis,
                            textDecoration = if (done) TextDecoration.LineThrough else null,
                            onTextLayout = { seaRow?.title?.layout = it },
                        )
                    }
                    if (shortTime.isNotBlank()) {
                        if (shortTime.isClockTime()) {
                            Num(
                                text = shortTime,
                                size = 12.5f,
                                modifier = Modifier.padding(top = 2.dp).then(seaRow?.timeModifier ?: Modifier).then(flown),
                                color = c.sub,
                                lineHeight = 18f,
                                onLayout = { seaRow?.time?.layout = it },
                            )
                        } else {
                            Say(
                                text = shortTime,
                                size = 12.5f,
                                modifier = Modifier.padding(top = 2.dp),
                                color = c.sub,
                                lines = 1,
                                line = 18f / 12.5f,
                            )
                        }
                    }
                }

                // 第二行：提要一句 / 录音时长与播放进度 / 待办时间状态
                when {
                    hasVoice -> {
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            val totalLabel = row.voiceDurationLabel.ifBlank {
                                val dur = playback?.durationMs ?: 0L
                                if (dur > 0L) formatVoiceDuration(dur) else ""
                            }
                            if (showPlayProgress && totalLabel.isNotBlank()) {
                                Num(
                                    text = "${formatVoiceDuration(playback!!.positionMs)} / $totalLabel",
                                    size = 13.5f,
                                    color = c.teal,
                                    lineHeight = 20f,
                                )
                            } else if (totalLabel.isNotBlank()) {
                                Num(
                                    text = totalLabel,
                                    size = 13.5f,
                                    color = c.sub,
                                    lineHeight = 20f,
                                )
                            }
                            val secondary = when {
                                playback?.status == PlaybackStatus.Unavailable && playback.error.isNotBlank() -> playback.error
                                row.excerpt.isNotBlank() -> row.excerpt
                                displayMeta.isNotBlank() -> displayMeta
                                else -> ""
                            }
                            if (secondary.isNotBlank()) {
                                val secColor = if (playback?.status == PlaybackStatus.Unavailable || row.meta.attention) c.rust else c.sub
                                if (highlightQuery.isNotBlank() && secondary == row.excerpt) {
                                    val annotated = remember(secondary, highlightQuery, c.teal) {
                                        highlightText(secondary, highlightQuery, c.teal)
                                    }
                                    Text(
                                        text = annotated,
                                        modifier = Modifier.weight(1f),
                                        style = sayStyle(13.5f, secColor, line = 20f / 13.5f),
                                        maxLines = excerptMaxLines,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                } else {
                                    Say(
                                        text = secondary,
                                        size = 13.5f,
                                        modifier = Modifier.weight(1f),
                                        color = secColor,
                                        lines = excerptMaxLines,
                                        line = 20f / 13.5f,
                                    )
                                }
                            }
                        }
                    }
                    row.excerpt.isNotBlank() -> {
                        if (highlightQuery.isNotBlank()) {
                            val annotatedExcerpt = remember(row.excerpt, highlightQuery, c.teal) {
                                highlightText(row.excerpt, highlightQuery, c.teal)
                            }
                            Text(
                                text = annotatedExcerpt,
                                modifier = Modifier.fillMaxWidth(),
                                style = sayStyle(13.5f, c.sub, line = 20f / 13.5f),
                                maxLines = excerptMaxLines,
                                overflow = TextOverflow.Ellipsis,
                            )
                        } else {
                            Say(
                                text = row.excerpt,
                                size = 13.5f,
                                modifier = Modifier.fillMaxWidth(),
                                color = c.sub,
                                lines = excerptMaxLines,
                                line = 20f / 13.5f,
                            )
                        }
                    }
                    taskStatusInSecondLine -> {
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            SpacedMetaText(
                                text = displayMeta,
                                size = 13.5f,
                                color = if (row.meta.attention) c.rust else c.sub,
                                strong = row.meta.attention,
                                line = 20f / 13.5f,
                                modifier = Modifier.weight(1f),
                            )
                            if (canConfirm) {
                                TideLink(
                                    label = "确认",
                                    color = c.teal,
                                    modifier = Modifier.clearAndSetSemantics {},
                                    act = onConfirmTime,
                                )
                            }
                        }
                    }
                    fallbackMetaInSecondLine -> {
                        SpacedMetaText(
                            text = displayMeta,
                            size = 13.5f,
                            color = if (row.meta.attention) c.rust else c.sub,
                            strong = row.meta.attention,
                            line = 20f / 13.5f,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }

                // 第三行（文章单行紧凑排法：未读、分类、六维刻条、一个最要紧的判断，放不下先省分类）
                if (hasArticleThirdRow) {
                    ArticleCompactMetaRow(
                        unread = row.unread,
                        category = row.category,
                        judgements = row.judgements,
                        topJudgement = row.judgementSummary.firstOrNull(),
                        dimmed = row.isReadArticle,
                        modifier = Modifier.fillMaxWidth().padding(top = 1.dp),
                    )
                }

                // 其余第三行元数据（待办提醒状态、想法续想线索、文件名、同步/思考状态）
                if (hasExtraThirdRow) {
                    FlowRow(
                        modifier = Modifier.fillMaxWidth().padding(top = 1.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (needsThirdRowTaskMeta) {
                            if (displayMeta.isNotBlank()) {
                                SpacedMetaText(
                                    text = displayMeta,
                                    size = 12.5f,
                                    color = if (row.meta.attention) c.rust else c.sub,
                                    strong = row.meta.attention,
                                    line = 18f / 12.5f,
                                )
                            }
                            if (canConfirm) {
                                TideLink(
                                    label = "确认",
                                    color = c.teal,
                                    modifier = Modifier.clearAndSetSemantics {},
                                    act = onConfirmTime,
                                )
                            }
                        }
                        if (needsThirdRowAlert) {
                            Say(displayMeta, 12.5f, color = c.rust, strong = true, lines = 1, line = 18f / 12.5f)
                        }
                        if (row.pendingVoiceProposalCount > 0) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                Box(Modifier.size(6.dp).clip(CircleShape).background(c.rust))
                                Say(
                                    if (row.pendingVoiceProposalCount > 1) "有 ${row.pendingVoiceProposalCount} 处改动待确认" else "有一处改动待确认",
                                    12.5f,
                                    color = c.rust,
                                    strong = true,
                                    lines = 1,
                                    line = 18f / 12.5f,
                                )
                            }
                        }
                        if (row.isThinking) {
                            Say("浮标在想", 12.5f, color = c.teal, strong = true, lines = 1, line = 18f / 12.5f)
                        }
                        if (row.discussionRounds > 0) {
                            Say("聊过 ${row.discussionRounds} 轮", 12.5f, color = c.sub, lines = 1, line = 18f / 12.5f)
                        }
                        if (row.ideaTrail.isNotBlank()) {
                            Say(row.ideaTrail, 12.5f, color = c.sub, lines = 1, line = 18f / 12.5f)
                        }
                        if (row.firstFileName.isNotBlank()) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Icon(painterResource(R.drawable.fubiao_attach), null, Modifier.size(13.dp), tint = c.teal)
                                val label = if (row.fileCount > 1) "${row.firstFileName} 等 ${row.fileCount} 个文件" else row.firstFileName
                                Say(label, 12.5f, color = c.sub, lines = 1, line = 18f / 12.5f)
                            }
                        }
                        if (row.localOnly) {
                            Say("仅存本机", 12.5f, color = c.sub, lines = 1, line = 18f / 12.5f)
                        }
                    }
                }
            }
        }
        if (showDivider) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .padding(start = 76.dp, end = 20.dp)
                    .height(1.dp)
                    .background(c.line)
            )
        }
    }
}

/** 去掉底层数据里的中点拼接，按浮标规范改为 10 dp 间距。 */
@Composable
private fun SpacedMetaText(
    text: String,
    size: Float,
    color: androidx.compose.ui.graphics.Color,
    strong: Boolean,
    line: Float,
    modifier: Modifier = Modifier,
) {
    val parts = remember(text) { text.split(" · ").map { it.trim() }.filter { it.isNotEmpty() } }
    if (parts.size <= 1) {
        Say(text = text, size = size, modifier = modifier, color = color, strong = strong, lines = 1, line = line)
    } else {
        Row(
            modifier = modifier,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            parts.forEachIndexed { idx, part ->
                Say(
                    text = part,
                    size = size,
                    modifier = if (idx == parts.lastIndex) Modifier.weight(1f, fill = false) else Modifier,
                    color = color,
                    strong = strong,
                    lines = 1,
                    line = line,
                )
            }
        }
    }
}

/**
 * 文章第三行单行紧凑排法：未读、分类、六维刻条、一个最要紧的判断。
 * 同一行放不下时优先省略分类（读屏 `row.accessibility` 仍念全部）。
 * 六维刻条用单个 Canvas 一次画完，避免每行多出 6 个圆角裁剪节点影响滚动流畅度。
 */
@Composable
private fun ArticleCompactMetaRow(
    unread: Boolean,
    category: String,
    judgements: List<JudgementMark>,
    topJudgement: JudgementMark?,
    dimmed: Boolean,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val barAlpha = if (dimmed) 0.72f else 1f
    val textAlpha = if (dimmed) 0.85f else 1f

    Layout(
        modifier = modifier,
        content = {
            if (unread) {
                Row(
                    Modifier.layoutId("unread"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Box(Modifier.size(6.dp).clip(CircleShape).background(c.teal))
                    Say("未读", 12.5f, color = c.teal, strong = true, lines = 1, line = 18f / 12.5f)
                }
            }
            if (category.isNotBlank()) {
                Say(category, 12.5f, Modifier.layoutId("category"), color = c.sub, lines = 1, line = 18f / 12.5f)
            }
            if (judgements.isNotEmpty()) {
                val barWidthDp = 3.5.dp
                val barGapDp = 3.dp
                val totalW = barWidthDp * judgements.size + barGapDp * (judgements.size - 1).coerceAtLeast(0)
                Canvas(Modifier.layoutId("bars").size(totalW, 10.dp)) {
                    val bw = barWidthDp.toPx()
                    val gap = barGapDp.toPx()
                    val cr = CornerRadius(1.5.dp.toPx(), 1.5.dp.toPx())
                    for (i in judgements.indices) {
                        val m = judgements[i]
                        val color = when {
                            m.tone > 0 -> c.goodBar
                            m.tone < 0 -> c.warnBar
                            else -> c.fairBar
                        }.copy(alpha = barAlpha)
                        drawRoundRect(color, Offset(i * (bw + gap), 0f), Size(bw, size.height), cr)
                    }
                }
            }
            if (topJudgement != null) {
                val color = when {
                    topJudgement.tone < 0 -> c.rust
                    topJudgement.tone == 0 -> c.fair
                    else -> c.sub
                }.copy(alpha = textAlpha)
                Say(topJudgement.text, 12.5f, Modifier.layoutId("judge"), color = color, lines = 1, line = 18f / 12.5f)
            }
        },
    ) { measurables, constraints ->
        val gapPx = 10.dp.roundToPx()
        val barJudgeGapPx = 8.dp.roundToPx()
        val loose = constraints.copy(minWidth = 0, minHeight = 0)

        val unreadP = measurables.firstOrNull { it.layoutId == "unread" }?.measure(loose)
        val catM = measurables.firstOrNull { it.layoutId == "category" }
        val barsP = measurables.firstOrNull { it.layoutId == "bars" }?.measure(loose)
        val judgeM = measurables.firstOrNull { it.layoutId == "judge" }

        // 先按完整内容量一遍，确认是否放得下分类。
        val judgeNatural = judgeM?.measure(loose)
        val catP = catM?.measure(loose)

        fun widthOf(includeCategory: Boolean, judgeW: Int): Int {
            var total = 0
            var count = 0
            fun add(w: Int, customGap: Int = gapPx) {
                if (count > 0) total += customGap
                total += w
                count++
            }
            unreadP?.let { add(it.width) }
            if (includeCategory) catP?.let { add(it.width) }
            barsP?.let { add(it.width) }
            if (judgeW > 0) add(judgeW, if (barsP != null) barJudgeGapPx else gapPx)
            return total
        }

        val showCat = catP != null && widthOf(includeCategory = true, judgeW = judgeNatural?.width ?: 0) <= constraints.maxWidth
        val fixedW = widthOf(includeCategory = showCat, judgeW = 0)
        val gapBeforeJudge = if (fixedW > 0) (if (barsP != null) barJudgeGapPx else gapPx) else 0
        val availJudge = (constraints.maxWidth - fixedW - gapBeforeJudge).coerceAtLeast(0)
        val judgeP = when {
            judgeM == null || judgeNatural == null -> null
            judgeNatural.width <= availJudge -> judgeNatural
            availJudge > 0 -> judgeM.measure(Constraints(minWidth = 0, maxWidth = availJudge, minHeight = 0, maxHeight = loose.maxHeight))
            else -> null
        }

        var rowH = 0
        unreadP?.let { rowH = max(rowH, it.height) }
        if (showCat) catP?.let { rowH = max(rowH, it.height) }
        barsP?.let { rowH = max(rowH, it.height) }
        judgeP?.let { rowH = max(rowH, it.height) }

        layout(constraints.maxWidth, rowH) {
            var x = 0
            var placed = 0
            fun placeItem(p: androidx.compose.ui.layout.Placeable, customGap: Int = gapPx) {
                if (placed > 0) x += customGap
                p.placeRelative(x, (rowH - p.height) / 2)
                x += p.width
                placed++
            }
            unreadP?.let { placeItem(it) }
            if (showCat) catP?.let { placeItem(it) }
            barsP?.let { placeItem(it) }
            judgeP?.let { placeItem(it, if (barsP != null) barJudgeGapPx else gapPx) }
        }
    }
}

private val TilePhotoCache = LruCache<String, Bitmap>(48)

/** 填充在 44×44 KindTile 内的真实笔记照片缩略图（后台解码 + 缓存）。 */
@Composable
private fun BoxScope.TilePhoto(
    attachmentId: String,
    imageCount: Int,
    store: Store,
    network: Network,
    canFetchRemote: Boolean,
) {
    val c = tones
    val cached = remember(attachmentId) { TilePhotoCache.get(attachmentId) }
    val bitmap by produceState(initialValue = cached, attachmentId, canFetchRemote) {
        if (value != null) return@produceState
        val decoded = withContext(Dispatchers.IO) {
            val local = store.attachment(attachmentId)
            val target = when {
                local.isFile -> local
                canFetchRemote -> runCatching { network.downloadThumbnail(attachmentId) }.getOrNull()
                else -> null
            }
            target?.let { MediaImport.decodeThumb(it, 160) }
        }
        if (decoded != null) {
            TilePhotoCache.put(attachmentId, decoded)
            value = decoded
        }
    }
    val bmp = bitmap
    if (bmp != null) {
        Image(
            bitmap = bmp.asImageBitmap(),
            contentDescription = null,
            contentScale = ContentScale.Crop,
            modifier = Modifier.fillMaxSize(),
        )
    } else {
        Icon(painterResource(R.drawable.fubiao_image), null, Modifier.size(20.dp), tint = c.note.ink)
    }
    if (imageCount > 1) {
        Box(
            Modifier
                .align(Alignment.BottomEnd)
                .padding(3.dp)
                .clip(RoundedCornerShape(5.dp))
                .background(c.toast)
                .padding(horizontal = 4.dp, vertical = 1.dp),
            contentAlignment = Alignment.Center,
        ) {
            Num(imageCount.toString(), 9.5f, color = c.onFill, lineHeight = 12f)
        }
    }
}

/** 挂在最近文章下方的唯一薄荷关联卡（docs/android-fubiao.md「首页 · 关联卡」）。 */
@Composable
internal fun HomeRelationInlineCard(
    relation: HomeRelationCard,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = tones
    TintCard(
        tone = Tint.Mint,
        modifier = modifier.padding(horizontal = 20.dp, vertical = 4.dp),
        act = onClick,
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(
                Modifier
                    .size(36.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(c.raised),
                contentAlignment = Alignment.Center,
            ) {
                Icon(painterResource(R.drawable.fubiao_link), null, Modifier.size(18.dp), tint = c.teal)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Say(relation.lead, 12.5f, color = c.teal, strong = true, lines = 1, line = 18f / 12.5f)
                Say(relation.relatedTitle, 14.5f, color = c.ink, strong = true, lines = 2, line = 21f / 14.5f)
            }
        }
    }
}

/** 点开首页关联卡后的浮层：为什么有关、两条记录、你写过的原话、「先收起」与「打开这条…」。 */
@Composable
internal fun HomeRelationSheet(
    relation: HomeRelationCard,
    now: Instant,
    zone: ZoneId,
    onDismiss: () -> Unit,
    onOpenRelated: () -> Unit,
) {
    val c = tones
    val relatedKind = Kind.from(relation.related.str("type"))
    val openLabel = "打开这条${kindWord(relatedKind)}"

    TideSheet(title = "两条记录接上了", close = onDismiss) {
        if (relation.reason.isNotBlank()) {
            Say(relation.reason, 14.5f, color = c.sub, line = 22f / 14.5f)
        }
        TideGroup(Modifier.padding(top = 4.dp)) {
            RelationSheetRecordItem(
                record = relation.article,
                subtitle = "${homeRowShortTime(relation.article, now, zone)} 收下的文章",
                divider = false,
            )
            RelationSheetRecordItem(
                record = relation.related,
                subtitle = "${homeRelationLead(relation.related, now, zone).removePrefix("接得上你")}${kindWord(relatedKind)}",
                divider = true,
            )
        }
        if (relation.quote.isNotBlank()) {
            TintCard(Tint.Mint, Modifier.padding(top = 2.dp)) {
                Say("你写过", 12.5f, color = c.teal, strong = true, line = 18f / 12.5f)
                Words(
                    text = relation.quote,
                    size = 15.5f,
                    color = c.ink,
                    lines = 4,
                    line = 24f / 15.5f,
                )
            }
        }
        Spacer(Modifier.height(6.dp))
        TidePair(
            secondary = "先收起",
            primary = openLabel,
            onSecondary = onDismiss,
            onPrimary = onOpenRelated,
        )
    }
}

@Composable
private fun RelationSheetRecordItem(
    record: JSONObject,
    subtitle: String,
    divider: Boolean,
) {
    val c = tones
    val kind = Kind.from(record.str("type"))
    Column(Modifier.fillMaxWidth()) {
        if (divider) {
            Box(Modifier.fillMaxWidth().height(1.dp).background(c.line))
        }
        Row(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            KindTile(kind = kind, size = 40.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Say(rowTitle(record), 15f, color = c.ink, strong = true, lines = 2, line = 22f / 15f)
                Say(subtitle, 12.5f, color = c.sub, lines = 1, line = 18f / 12.5f)
            }
        }
    }
}

/** 空白首页（41M）：纸面放「收下第一条」和三行引导，点了直接打开对应类型的输入。 */
@Composable
internal fun HomeEmptyWelcome(
    paired: Boolean,
    onPickKind: (Kind) -> Unit,
    onEmailLogin: () -> Unit = {},
    onConnectServer: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val c = tones
    Column(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 18.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = "收下第一条",
                modifier = Modifier.semantics { heading() },
                style = sayStyle(20f, c.ink, line = 30f / 20f).copy(fontWeight = FontWeight.SemiBold),
            )
            if (!paired) {
                Box(
                    Modifier
                        .clip(CircleShape)
                        .background(c.mint)
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                ) {
                    Say("仅存本机", 12.5f, color = c.teal, strong = true, lines = 1, line = 18f / 12.5f)
                }
            }
        }
        Say(
            "从一句话开始，随时可以回来接着想。",
            13.5f,
            color = c.sub,
            line = 20f / 13.5f,
        )
        Spacer(Modifier.height(6.dp))
        WelcomeActionRow(
            kind = Kind.idea,
            title = "记一个想法",
            detail = "打字或按住说话",
            showDivider = true,
            onClick = { onPickKind(Kind.idea) },
        )
        WelcomeActionRow(
            kind = Kind.article,
            title = "收个链接",
            detail = "粘贴网址，稍后再读",
            showDivider = true,
            onClick = { onPickKind(Kind.article) },
        )
        WelcomeActionRow(
            kind = Kind.task,
            title = "记一件待办",
            detail = "提醒时间由你决定",
            showDivider = false,
            onClick = { onPickKind(Kind.task) },
        )
        if (!paired) {
            Spacer(Modifier.height(6.dp))
            TintCard(Tint.Mint) {
                Say("多台设备同步，开启提炼和转写", 15f, color = c.ink, strong = true, line = 22f / 15f)
                Say("不登录也能一直在这台手机上记。", 13.5f, color = c.sub, line = 20f / 13.5f)
                val largeFont = androidx.compose.ui.platform.LocalDensity.current.fontScale > 1.2f
                if (largeFont) {
                    Column(
                        Modifier.fillMaxWidth().padding(top = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        TidePrimary("邮箱登录", Modifier.fillMaxWidth(), act = onEmailLogin)
                        HomeCardSecondaryButton("连自己的服务器", Modifier.fillMaxWidth(), onConnectServer)
                    }
                } else {
                    Row(
                        Modifier.fillMaxWidth().padding(top = 8.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        TidePrimary("邮箱登录", Modifier.weight(1f), act = onEmailLogin)
                        HomeCardSecondaryButton("连自己的服务器", Modifier.weight(1f), onConnectServer)
                    }
                }
            }
        }
    }
}

@Composable
private fun HomeCardSecondaryButton(label: String, modifier: Modifier, act: () -> Unit) {
    val c = tones
    Box(
        modifier
            .clip(CircleShape)
            .tideClick(base = c.raised, action = act)
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Say(label, 14.5f, color = c.teal, strong = true, line = 20f / 14.5f, align = androidx.compose.ui.text.style.TextAlign.Center)
    }
}

@Composable
private fun WelcomeActionRow(
    kind: Kind,
    title: String,
    detail: String,
    showDivider: Boolean,
    onClick: () -> Unit,
) {
    val c = tones
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .tideClick(action = onClick)
                .defaultMinSize(minHeight = 68.dp)
                .padding(vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            KindTile(kind = kind, size = 44.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = title,
                    style = sayStyle(16f, c.ink, line = 23f / 16f).copy(fontWeight = FontWeight.SemiBold),
                )
                Say(detail, 13.5f, color = c.sub, lines = 1, line = 20f / 13.5f)
            }
            Icon(painterResource(R.drawable.sunset_arrow_right), null, Modifier.size(16.dp), tint = c.sub)
        }
        if (showDivider) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .padding(start = 56.dp)
                    .height(1.dp)
                    .background(c.line)
            )
        }
    }
}
