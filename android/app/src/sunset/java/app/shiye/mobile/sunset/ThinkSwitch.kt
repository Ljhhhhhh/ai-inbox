package app.shiye.mobile.sunset

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import app.shiye.mobile.Kind
import app.shiye.mobile.R

/** 首屏输入条、快速收下和分享页共用的叫法，三处认得出是同一个开关。 */
internal const val ThinkLabel = "主动思考"

/** 打开后会得到什么。阅读要先提炼完才开始想。 */
internal fun thinkNote(kind: Kind): String =
    if (kind == Kind.article) "读完给个判断，再问一句" else "收下给个判断，再问一句"

/** 实心是开，空心是关，不只靠颜色分辨。 */
@Composable
private fun ThinkStar(on: Boolean, size: Dp, tint: Color) =
    Icon(painterResource(if (on) R.drawable.sunset_sparkle else R.drawable.shiye_sparkle), null, Modifier.size(size), tint = tint)

/** 「主动思考」胶囊开关。[label] 为假时只留星芒，读屏照样念全名和开关状态。 */
@Composable
internal fun ThinkChip(on: Boolean, modifier: Modifier = Modifier, label: Boolean = true, enabled: Boolean = true, change: (Boolean) -> Unit) {
    val c = tones
    val fill by animateColorAsState(if (on) c.thinkOn else c.thinkOn.copy(alpha = 0f), tween(160), label = "think-fill")
    val stroke by animateColorAsState(if (on) c.thinkOn else c.thumbStroke, tween(160), label = "think-stroke")
    val ink = (if (on) c.act else c.quiet).let { if (enabled) it else it.copy(alpha = .5f) }
    Box(
        modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).clip(RoundedCornerShape(24.dp))
            .toggleable(on, enabled = enabled, role = Role.Switch, onValueChange = change)
            .semantics { contentDescription = ThinkLabel },
        contentAlignment = Alignment.Center
    ) {
        Row(
            Modifier.defaultMinSize(minWidth = 36.dp, minHeight = 36.dp).clip(CircleShape).background(fill).border(1.dp, stroke, CircleShape)
                .padding(horizontal = if (label) 11.dp else 9.dp).clearAndSetSemantics {},
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally)
        ) {
            ThinkStar(on, 16.dp, ink)
            if (label) Say(ThinkLabel, 13f, color = ink, strong = on, lines = 1, line = 18f / 13f)
        }
    }
}

/** 分享页的整行开关：说清开了会得到什么，右边是开关本身。 */
@Composable
internal fun ThinkRow(on: Boolean, kind: Kind, modifier: Modifier = Modifier, enabled: Boolean = true, change: (Boolean) -> Unit) {
    val c = tones
    Row(
        modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(c.soft)
            .toggleable(on, enabled = enabled, role = Role.Switch, onValueChange = change)
            .heightIn(min = 60.dp).padding(start = 14.dp, end = 14.dp, top = 9.dp, bottom = 9.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        ThinkStar(on, 20.dp, if (on) c.act else c.quiet)
        Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
            Say(ThinkLabel, 15.5f, strong = true, line = 22f / 15.5f)
            Say(if (on) thinkNote(kind) else if (kind == Kind.article) "这次只提炼，不多想" else "这次只存着，不多想",
                13f, color = c.quiet, line = 19f / 13f)
        }
        SwitchTrack(on)
    }
}

@Composable
private fun SwitchTrack(on: Boolean) {
    val c = tones
    val track by animateColorAsState(if (on) c.act else c.act.copy(alpha = 0f), tween(160), label = "switch-track")
    val stroke by animateColorAsState(if (on) c.act else c.quiet, tween(160), label = "switch-stroke")
    val thumb by animateColorAsState(if (on) c.onAct else c.quiet, tween(160), label = "switch-thumb")
    val x by animateDpAsState(if (on) 21.dp else 5.dp, tween(180, easing = EaseOut), label = "switch-x")
    Box(Modifier.size(46.dp, 28.dp).clip(CircleShape).background(track).border(1.5.dp, stroke, CircleShape)) {
        Box(Modifier.align(Alignment.CenterStart).offset { IntOffset(x.roundToPx(), 0) }
            .size(20.dp).clip(CircleShape).background(thumb))
    }
}
