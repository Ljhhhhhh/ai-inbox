package app.fubiao.mobile.sunset

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.fubiao.mobile.Kind
import app.fubiao.mobile.R

private val TideNumbers = FontFamily(
    Font(R.font.tide_num_medium, FontWeight.Medium),
    Font(R.font.tide_num_semibold, FontWeight.SemiBold),
)

@Composable
internal fun Num(text: String, size: Float, modifier: Modifier = Modifier, color: Color = tones.ink,
                 weight: FontWeight = FontWeight.Medium, letterSpacing: Float = 0f, lineHeight: Float = size * 1.38f,
                 onLayout: (TextLayoutResult) -> Unit = {}) =
    Text(text, modifier, color, fontFamily = TideNumbers, fontWeight = weight, fontSize = size.sp,
        lineHeight = lineHeight.sp, letterSpacing = letterSpacing.sp, onTextLayout = onLayout)

@Composable
internal fun Words(text: String, size: Float = 16.5f, modifier: Modifier = Modifier, color: Color = tones.body,
                   medium: Boolean = false, lines: Int = Int.MAX_VALUE, line: Float = 28f / 16.5f,
                   struck: Boolean = false, hang: Dp = 0.dp, onLayout: (TextLayoutResult) -> Unit = {}) =
    Text(text, modifier, style = sayStyle(size, color, line = line).copy(
        fontWeight = if (medium) FontWeight.SemiBold else FontWeight.Normal).hanging(hang),
        maxLines = lines, overflow = TextOverflow.Ellipsis,
        textDecoration = if (struck) TextDecoration.LineThrough else null, onTextLayout = onLayout)

internal enum class Tint { Mint, Field, Warn, Error }

@Composable
private fun Tint.background() = when (this) {
    Tint.Mint -> tones.mint
    Tint.Field -> tones.field
    Tint.Warn -> tones.warn
    Tint.Error -> tones.err
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun Modifier.tideClick(
    enabled: Boolean = true, base: Color = Color.Transparent, pressed: Color? = null,
    role: Role? = Role.Button, onLong: (() -> Unit)? = null, action: () -> Unit,
): Modifier {
    val source = remember { MutableInteractionSource() }
    val down by source.collectIsPressedAsState()
    val ink = tones.ink.copy(alpha = .06f)
    val color = animateColorAsState(
        if (down) pressed ?: ink.compositeOver(base) else base,
        tween(120, easing = LinearEasing), label = "tide-press",
    )
    val press = if (onLong == null) clickable(source, indication = null, enabled = enabled, role = role, onClick = action)
        else combinedClickable(source, indication = null, enabled = enabled, role = role, onLongClick = onLong, onClick = action)
    return press.drawBehind { drawRect(color.value) }
}

@Composable
internal fun TidePrimary(label: String, modifier: Modifier = Modifier, enabled: Boolean = true,
                         icon: Int? = null, act: () -> Unit) =
    TideButton(label, modifier, enabled, primary = true, icon = icon, act = act)

@Composable
internal fun TideSoft(label: String, modifier: Modifier = Modifier, enabled: Boolean = true,
                      icon: Int? = null, act: () -> Unit) =
    TideButton(label, modifier, enabled, primary = false, icon = icon, act = act)

@Composable
private fun TideButton(label: String, modifier: Modifier, enabled: Boolean, primary: Boolean, icon: Int?, act: () -> Unit) {
    val c = tones
    val color = if (!enabled) c.sub else if (primary) c.onFill else c.teal
    Row(modifier.clip(CircleShape)
        .tideClick(enabled, if (primary && enabled) c.fill else c.field, if (primary && enabled) c.fillPressed else null, action = act)
        .sizeIn(minWidth = 48.dp, minHeight = 48.dp).padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) Icon(painterResource(icon), null, Modifier.size(18.dp), tint = color)
        Say(label, 15f, Modifier.weight(1f, fill = false), color = color,
            strong = true, line = 22f / 15f, align = TextAlign.Center)
    }
}

@Composable
internal fun TidePair(secondary: String, primary: String, onSecondary: () -> Unit, onPrimary: () -> Unit,
                      modifier: Modifier = Modifier, enabled: Boolean = true, secondaryEnabled: Boolean = true) {
    if (LocalDensity.current.fontScale > 1.3f) {
        Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            TidePrimary(primary, Modifier.fillMaxWidth(), enabled, act = onPrimary)
            TideSoft(secondary, Modifier.fillMaxWidth(), secondaryEnabled, act = onSecondary)
        }
    } else {
        Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            TideSoft(secondary, Modifier.weight(4f), secondaryEnabled, act = onSecondary)
            TidePrimary(primary, Modifier.weight(6f), enabled, act = onPrimary)
        }
    }
}

/** 行内纯文字按钮打头时向左收 8 dp，让文字左缘与正文对齐，点按区仍保留 48 dp。 */
internal val TideLinkFlush = Modifier.offset(x = (-8).dp)

@Composable
internal fun TideLink(label: String, modifier: Modifier = Modifier, arrow: Boolean = false,
                      enabled: Boolean = true, color: Color = tones.teal, act: () -> Unit) {
    Row(modifier.clip(RoundedCornerShape(12.dp)).tideClick(enabled, action = act)
        .sizeIn(minWidth = 48.dp, minHeight = 48.dp).padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Say(label, 15f, Modifier.weight(1f, fill = false), color = if (enabled) color else tones.sub,
            strong = true, line = 22f / 15f)
        if (arrow) Chevron(color)
    }
}

@Composable
private fun Chevron(color: Color) = Icon(painterResource(R.drawable.sunset_arrow_right), null, Modifier.size(16.dp), tint = color)

@Composable
internal fun KindTile(kind: Kind, modifier: Modifier = Modifier, done: Boolean = false, due: Boolean = false,
                      voice: Boolean = false, playing: Boolean = false, progress: (() -> Float)? = null,
                      label: String? = null, size: Dp = 44.dp, act: (() -> Unit)? = null,
                      photo: (@Composable BoxScope.() -> Unit)? = null) {
    val c = tones
    val tile = if (due) c.due else c.tile(kind)
    val shape = RoundedCornerShape(14.dp)
    Box(modifier.then(if (act == null) Modifier else Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp)
        .clip(shape).tideClick(action = act))
        .then(if (label == null) Modifier else Modifier.semantics { contentDescription = label }),
        contentAlignment = Alignment.Center) {
        Box(Modifier.size(size).clip(shape).background(tile.bg).drawBehind {
            val played = progress?.invoke()?.coerceIn(0f, 1f) ?: return@drawBehind
            val inset = 3.dp.toPx()
            val stroke = Stroke(2.dp.toPx())
            val bounds = Size(this.size.width - 2 * inset, this.size.height - 2 * inset)
            drawArc(tile.ink.copy(alpha = .22f), -90f, 360f, false, Offset(inset, inset), bounds, style = stroke)
            drawArc(tile.ink, -90f, 360f * played, false, Offset(inset, inset), bounds, style = stroke)
        }, contentAlignment = Alignment.Center) {
            when {
                photo != null -> photo()
                voice && progress == null -> VoiceBars(tile.ink, Modifier.size(22.dp))
                voice -> Canvas(Modifier.size(18.dp)) {
                    if (playing) {
                        drawRect(tile.ink, Offset(this.size.width * .23f, this.size.height * .13f), Size(this.size.width * .17f, this.size.height * .74f))
                        drawRect(tile.ink, Offset(this.size.width * .60f, this.size.height * .13f), Size(this.size.width * .17f, this.size.height * .74f))
                    } else drawPath(Path().apply {
                        moveTo(this@Canvas.size.width * .27f, this@Canvas.size.height * .10f)
                        lineTo(this@Canvas.size.width * .84f, this@Canvas.size.height * .50f)
                        lineTo(this@Canvas.size.width * .27f, this@Canvas.size.height * .90f)
                        close()
                    }, tile.ink)
                }
                else -> KindIcon(kind, done, tile.ink, tile.bg, size = 22.dp)
            }
        }
    }
}

@Composable
internal fun TintCard(tone: Tint, modifier: Modifier = Modifier, act: (() -> Unit)? = null,
                      content: @Composable ColumnScope.() -> Unit) {
    val surface = tone.background()
    Row(modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp))
        .then(if (act == null) Modifier.background(surface) else Modifier.tideClick(base = surface, action = act))
        .heightIn(min = if (act == null) 0.dp else 48.dp).padding(16.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp), content = content)
        if (act != null) Chevron(tones.teal)
    }
}

@Composable
internal fun TideGroup(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) =
    Column(modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(tones.field), content = content)

@Composable
internal fun TideRow(label: String, modifier: Modifier = Modifier, value: String? = null, icon: Int? = null,
                     divider: Boolean = false, danger: Boolean = false, enabled: Boolean = true,
                     trailing: (@Composable () -> Unit)? = null, act: (() -> Unit)? = null) {
    val c = tones
    val color = if (!enabled) c.sub else if (danger) c.rust else c.ink
    Column(modifier.fillMaxWidth()) {
        if (divider) Spacer(Modifier.fillMaxWidth().height(1.dp).background(c.line))
        Row(Modifier.fillMaxWidth()
            .then(if (act == null) Modifier else Modifier.tideClick(enabled = enabled, action = act))
            .heightIn(min = 54.dp).padding(horizontal = 14.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (icon != null) Icon(painterResource(icon), null, Modifier.size(20.dp), tint = if (!enabled) c.sub else if (danger) c.rust else c.teal)
            Say(label, 15f, Modifier.weight(1f), color = color, line = 22f / 15f)
            if (value != null) Say(value, 13.5f, Modifier.widthIn(max = 160.dp), color = c.sub, align = TextAlign.End)
            if (trailing != null) trailing() else if (act != null) Chevron(if (!enabled) c.sub else if (danger) c.rust else c.teal)
        }
    }
}

@Composable
internal fun <T> TideChips(options: List<T>, selected: T, label: (T) -> String, modifier: Modifier = Modifier,
                           enabled: Boolean = true, onSelect: (T) -> Unit) {
    val c = tones
    Row(modifier.horizontalScroll(rememberScrollState()).selectableGroup(), horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically) {
        for (option in options) {
            val active = option == selected
            val source = remember { MutableInteractionSource() }
            val pressed by source.collectIsPressedAsState()
            val base = if (active) c.mint else c.field
            val color = animateColorAsState(if (pressed) c.ink.copy(alpha = .06f).compositeOver(base) else base,
                tween(120, easing = LinearEasing), label = "tide-chip")
            Box(Modifier.clip(CircleShape).selectable(active, source, null, enabled, Role.RadioButton) { onSelect(option) }
                .sizeIn(minWidth = 48.dp, minHeight = 48.dp).padding(vertical = 6.dp)
                .clip(CircleShape).drawBehind { drawRect(color.value) }.padding(horizontal = 12.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center) {
                Say(label(option), 13.5f, color = if (active) c.teal else c.sub, strong = active, line = 20f / 13.5f)
            }
        }
    }
}

@Composable
internal fun TideSwitch(checked: Boolean, onCheckedChange: (Boolean) -> Unit, modifier: Modifier = Modifier,
                        enabled: Boolean = true, label: String? = null) {
    Box(modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp)
        .toggleable(checked, remember { MutableInteractionSource() }, null, enabled, Role.Switch, onCheckedChange)
        .then(if (label == null) Modifier else Modifier.semantics { contentDescription = label }),
        contentAlignment = Alignment.Center) { TideSwitchTrack(checked, enabled) }
}

@Composable
internal fun TideSwitchTrack(checked: Boolean, enabled: Boolean = true) {
    val c = tones
    val track = animateColorAsState(if (checked) c.fill else c.trackOff, tween(120, easing = LinearEasing), label = "tide-switch")
    val position = animateFloatAsState(if (checked) 1f else 0f, tween(120, easing = LinearEasing), label = "tide-knob")
    Canvas(Modifier.size(44.dp, 26.dp)) {
        drawRoundRect(track.value, cornerRadius = CornerRadius(size.height / 2), alpha = if (enabled) 1f else .5f)
        drawCircle(Color.White, 9.dp.toPx(), Offset(13.dp.toPx() + position.value * (size.width - 26.dp.toPx()), center.y))
    }
}

@Composable
internal fun TideField(value: String, onValueChange: (String) -> Unit, hint: String, modifier: Modifier = Modifier,
                       singleLine: Boolean = true, maxLines: Int = if (singleLine) 1 else 6, enabled: Boolean = true,
                       leading: (@Composable () -> Unit)? = null, trailing: (@Composable () -> Unit)? = null,
                       keyboardOptions: KeyboardOptions = KeyboardOptions.Default) {
    val c = tones
    BasicTextField(value, onValueChange, modifier, enabled = enabled, singleLine = singleLine, maxLines = maxLines,
        textStyle = sayStyle(16.5f, c.body, line = 28f / 16.5f), cursorBrush = SolidColor(c.teal),
        keyboardOptions = keyboardOptions, decorationBox = { input ->
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(c.field)
                .heightIn(min = 52.dp).padding(horizontal = 12.dp, vertical = if (singleLine) 6.dp else 12.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                leading?.invoke()
                Box(Modifier.weight(1f)) {
                    if (value.isEmpty()) Say(hint, 16.5f, color = c.hint, line = 28f / 16.5f)
                    input()
                }
                trailing?.invoke()
            }
        })
}

@Composable
internal fun TideNotice(tone: Tint, icon: Int, title: String, detail: String? = null, modifier: Modifier = Modifier,
                        action: (() -> Unit)? = null) = TintCard(tone, modifier, action) {
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(painterResource(icon), null, Modifier.size(18.dp), tint = if (tone == Tint.Warn || tone == Tint.Error) tones.rust else tones.teal)
        Column(Modifier.weight(1f)) {
            Say(title, 14.5f, strong = true, line = 22f / 14.5f)
            if (!detail.isNullOrBlank()) Say(detail, 13.5f, color = tones.sub, line = 20f / 13.5f)
        }
    }
}

@Composable
internal fun TideState(icon: Int, title: String, detail: String? = null, modifier: Modifier = Modifier,
                       actions: @Composable ColumnScope.() -> Unit = {}) =
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.size(52.dp).clip(RoundedCornerShape(14.dp)).background(tones.mint), contentAlignment = Alignment.Center) {
            Icon(painterResource(icon), null, Modifier.size(24.dp), tint = tones.teal)
        }
        Say(title, 20f, Modifier.semantics { heading() }, strong = true, line = 1.5f)
        if (!detail.isNullOrBlank()) Say(detail, 13.5f, color = tones.sub, line = 20f / 13.5f)
        actions()
    }

@Composable
internal fun TideToast(receipt: Receipt, modifier: Modifier = Modifier, act: (() -> Unit)? = receipt.act) {
    val c = tones
    Row(modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(if (receipt.good) c.toast else c.toastErr)
        .heightIn(min = 54.dp).padding(start = 14.dp, end = 8.dp, top = 3.dp, bottom = 3.dp)
        .semantics { liveRegion = LiveRegionMode.Polite },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (receipt.good) Icon(painterResource(R.drawable.sunset_tick), null, Modifier.size(18.dp), tint = c.toastAct)
        Say(receipt.text, 14.5f, Modifier.weight(1f), color = c.onFill, line = 22f / 14.5f)
        if (act != null) TideLink(receipt.label, color = if (receipt.good) c.toastAct else c.onFill, act = act)
    }
}
