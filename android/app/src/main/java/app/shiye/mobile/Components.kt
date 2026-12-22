package app.shiye.mobile

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlin.math.abs
import kotlin.math.roundToInt

/** 类型图标的淡彩底块。待办未完成是空心圆，完成后才是带勾的实心圆。 */
@Composable
internal fun TypeTile(kind: Kind, done: Boolean = false, spoken: Boolean = false, attention: Boolean = false) {
    val colors = ShiyePalette
    val tint = if (attention) colors.orangeText else kind.tint(colors)
    Box(
        Modifier.size(36.dp).clip(RoundedCornerShape(10.dp)).background(tint.copy(alpha = if (done) .07f else .12f)),
        contentAlignment = Alignment.Center
    ) {
        if (done) {
            Icon(painterResource(R.drawable.shiye_task_done), "已完成待办", Modifier.size(20.dp), tint = tint)
            Icon(painterResource(R.drawable.shiye_task_check), null, Modifier.size(20.dp), tint = colors.paper)
        } else {
            Icon(painterResource(if (spoken) R.drawable.shiye_voice else kind.icon), kind.label, Modifier.size(20.dp), tint = tint)
        }
    }
}

/** 失败和需要留意的说明：警示图标加锈红字，不只靠颜色区分。 */
@Composable
internal fun WarningText(text: String, color: Color = ShiyePalette.rust, style: TextStyle = MaterialTheme.typography.bodySmall) {
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        // 图标跟着首行居中，字体放大时一起变大。
        val line = with(LocalDensity.current) { style.lineHeight.toDp() }
        Box(Modifier.height(line), contentAlignment = Alignment.Center) {
            Icon(painterResource(R.drawable.shiye_alert), null, Modifier.size(line * .74f), tint = color)
        }
        Text(text, Modifier.weight(1f, fill = false), color = color, style = style)
    }
}

/** 只负责画开关；点击由外层整行处理，读屏能读到一个开关。 */
@Composable
internal fun ShiyeSwitch(on: Boolean) {
    val colors = ShiyePalette
    val track by animateColorAsState(if (on) colors.pine else Color.Transparent, tween(FeedbackMillis), label = "switch-track")
    val x by animateDpAsState(if (on) 17.dp else 5.dp, tween(FeedbackMillis), label = "switch-thumb")
    val size by animateDpAsState(if (on) 16.dp else 12.dp, tween(FeedbackMillis), label = "switch-size")
    Box(Modifier.size(36.dp, 22.dp).clip(CircleShape).background(track)
        .border(1.5.dp, if (on) colors.pine else colors.quiet, CircleShape)) {
        Box(Modifier.align(Alignment.CenterStart).offset(x = x).size(size).clip(CircleShape)
            .background(if (on) colors.onPine else colors.quiet))
    }
}

/** 「保存后思考」：开和关靠滑块位置、描边和底色区分，文字不变。 */
@Composable
internal fun ThinkChip(on: Boolean, enabled: Boolean, toggle: (Boolean) -> Unit) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(20.dp)
    val fill by animateColorAsState(if (on) colors.moss else Color.Transparent, tween(FeedbackMillis), label = "think-fill")
    Row(
        Modifier.height(34.dp).clip(shape).background(fill)
            .border(1.dp, if (on) colors.pine else colors.composerBorder, shape)
            .toggleable(on, enabled = enabled, role = Role.Switch, onValueChange = toggle)
            .padding(start = 12.dp, end = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text("保存后思考", fontSize = 12.5.sp, color = if (on) colors.pine else colors.quiet,
            fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium)
        ShiyeSwitch(on)
    }
}

/** 设置页与确认面板共用：整圈同色描边的分组卡。 */
@Composable
internal fun CardGroup(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(16.dp)
    Column(
        modifier.fillMaxWidth().clip(shape).background(colors.composerSurface).border(1.dp, colors.rule, shape)
            .padding(horizontal = 16.dp, vertical = 2.dp),
        content = content
    )
}

@Composable
internal fun SettingRow(title: String, subtitle: String? = null, warning: Boolean = false, onClick: (() -> Unit)? = null,
                        trailing: @Composable RowScope.() -> Unit = {}) {
    val colors = ShiyePalette
    Row(
        Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
            .heightIn(min = 52.dp).padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = colors.ink)
            val style = TextStyle(fontSize = 12.sp, lineHeight = 17.sp)
            if (!subtitle.isNullOrBlank()) {
                if (warning) WarningText(subtitle, style = style) else Text(subtitle, color = colors.quiet, style = style)
            }
        }
        trailing()
    }
}

@Composable
internal fun RowAction(label: String) = Text(label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = ShiyePalette.pine)

/** 淡色胶囊按钮：标签 + 可选图标。 */
@Composable
internal fun Pill(label: String, icon: Int? = null, enabled: Boolean = true, action: () -> Unit) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(22.dp)
    Row(
        Modifier.heightIn(min = 44.dp).clip(shape).border(1.dp, colors.rule, shape)
            .clickable(enabled = enabled, role = Role.Button, onClick = action).padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp)
    ) {
        if (icon != null) Icon(painterResource(icon), null, Modifier.size(16.dp), tint = colors.pine)
        Text(label, fontSize = 13.sp, fontWeight = FontWeight.Medium, color = colors.pine)
    }
}

/** [short] 用在窄屏或大字体下，避免标题栏里的字被截断。 */
internal enum class SyncBadge(val label: String, val warning: Boolean = false, val short: String = label) {
    None(""), Syncing("同步中"), Offline("离线 · 待同步", short = "待同步"), Failed("同步失败", true),
    /** 从未连接过服务器，这是正常状态。 */
    Local("仅本机"),
    /** 配过对，但登录已失效。 */
    Expired("需重新连接", true, "需重连"),
    /** 还没连接，但有内容必须先修正才能上传。 */
    Invalid("内容需修正", true, "需修正")
}

internal fun syncBadge(paired: Boolean, everPaired: Boolean, rejected: Boolean, syncError: Boolean, waiting: Boolean,
                       online: Boolean): SyncBadge = when {
    !paired && everPaired -> SyncBadge.Expired
    !paired -> if (rejected) SyncBadge.Invalid else SyncBadge.Local
    rejected || syncError -> SyncBadge.Failed
    !waiting -> SyncBadge.None
    !online -> SyncBadge.Offline
    else -> SyncBadge.Syncing
}

/** 屏幕窄或字体放大，一行放不下常规间距。 */
@Composable
internal fun cramped(): Boolean = LocalConfiguration.current.let { it.screenWidthDp / it.fontScale < 380f }

/** 标题旁的同步小状态；正常已同步时什么都不显示。 */
@Composable
internal fun SyncChip(badge: SyncBadge, open: () -> Unit) {
    if (badge == SyncBadge.None) return
    val colors = ShiyePalette
    val failed = badge.warning
    Row(
        Modifier.clip(CircleShape).background(if (failed) colors.warm else colors.moss)
            .clickable(role = Role.Button, onClickLabel = if (badge == SyncBadge.Local) "连接服务器" else "查看同步状态", onClick = open)
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        if (badge != SyncBadge.Local) Icon(painterResource(if (failed) R.drawable.shiye_cloud_alert else R.drawable.shiye_cloud_upload), null,
            Modifier.size(12.dp), tint = if (failed) colors.rust else colors.quiet)
        Text(if (cramped()) badge.short else badge.label, fontSize = 11.sp, color = if (failed) colors.rust else colors.quiet, maxLines = 1)
    }
}

/**
 * 左滑归档、右滑完成。只在松手时判定，拖到一半退回不会触发；撤销放在底部提示条。
 */
@Composable
internal fun SwipeRow(archive: (() -> Unit)?, complete: (() -> Unit)?, content: @Composable () -> Unit) {
    val colors = ShiyePalette
    val dark = colors.paper == DarkShiyeColors.paper
    val currentArchive by rememberUpdatedState(archive)
    val currentComplete by rememberUpdatedState(complete)
    // 有意不用可保存状态：撤销归档后行应当回到原位。
    var drag by remember { mutableFloatStateOf(0f) }
    var width by remember { mutableIntStateOf(0) }
    val flick = with(LocalDensity.current) { 900.dp.toPx() }
    suspend fun slide(target: Float) = animate(drag, target, animationSpec = tween(FeedbackMillis)) { value, _ -> drag = value }

    Box(
        Modifier.fillMaxWidth().onSizeChanged { width = it.width }
            .semantics {
                customActions = listOfNotNull(
                    archive?.let { CustomAccessibilityAction("归档") { it(); true } },
                    complete?.let { CustomAccessibilityAction("标为完成") { it(); true } }
                )
            }
            .draggable(
                state = rememberDraggableState { delta ->
                    drag = (drag + delta).coerceIn(
                        if (currentArchive != null) -width.toFloat() else 0f,
                        if (currentComplete != null) width.toFloat() else 0f
                    )
                },
                orientation = Orientation.Horizontal,
                enabled = archive != null || complete != null,
                onDragStopped = { velocity ->
                    val far = abs(drag) > width * 0.35f
                    val flung = abs(velocity) > flick && abs(drag) > width * 0.12f && velocity * drag > 0
                    when {
                        !far && !flung -> slide(0f)
                        drag < 0 -> {
                            slide(-width.toFloat())
                            currentArchive?.invoke()
                            // 行随数据移出列表；万一没有移出，放回原位。
                            delay(400)
                            drag = 0f
                        }
                        else -> {
                            currentComplete?.invoke()
                            slide(0f)
                        }
                    }
                }
            )
    ) {
        if (drag != 0f) {
            val toArchive = drag < 0
            val fill = if (toArchive) Color(if (dark) 0xFF3A2C18 else 0xFFE8D9C8) else colors.pine
            val tint = if (toArchive) colors.amber else colors.onPine
            Row(
                Modifier.matchParentSize().background(fill).padding(horizontal = 26.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp, if (toArchive) Alignment.End else Alignment.Start)
            ) {
                Icon(painterResource(if (toArchive) R.drawable.shiye_archive else R.drawable.shiye_check), null,
                    Modifier.size(20.dp), tint = tint)
                Text(if (toArchive) "归档" else "完成", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = tint)
            }
        }
        Box(Modifier.fillMaxWidth().offset { IntOffset(drag.roundToInt(), 0) }.background(colors.paper)) { content() }
    }
}
