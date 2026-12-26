package app.fubiao.mobile.sunset

import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.Kind
import app.fubiao.mobile.R

/** 首屏输入条、快速收下和分享页共用的叫法，三处认得出是同一个开关。 */
internal const val ThinkLabel = "主动思考"

/** 打开后会得到什么。阅读要先提炼完才开始想。 */
internal fun thinkNote(kind: Kind): String =
    if (kind == Kind.article) "读完给个判断，再问一句" else "收下给个判断，再问一句"

/** 「主动思考」用同一套开关，收起时保留可读名称。 */
@Composable
internal fun ThinkChip(on: Boolean, modifier: Modifier = Modifier, label: Boolean = true, enabled: Boolean = true, change: (Boolean) -> Unit) {
    if (!label) TideSwitch(on, change, modifier, enabled, ThinkLabel)
    else Row(modifier.clip(RoundedCornerShape(12.dp))
        .toggleable(on, remember { MutableInteractionSource() }, null, enabled, Role.Switch, change)
        .heightIn(min = 48.dp).padding(horizontal = 5.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Say(ThinkLabel, 13.5f, color = if (enabled) tones.ink else tones.sub, line = 20f / 13.5f)
        TideSwitchTrack(on, enabled)
    }
}

@Composable
internal fun ThinkRow(on: Boolean, kind: Kind, modifier: Modifier = Modifier, enabled: Boolean = true, change: (Boolean) -> Unit) {
    val c = tones
    Row(modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(c.mint)
        .toggleable(on, remember { MutableInteractionSource() }, null, enabled, Role.Switch, change)
        .heightIn(min = 60.dp).padding(horizontal = 14.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Icon(painterResource(R.drawable.fubiao_sparkle), null, Modifier.size(20.dp), tint = if (on) c.teal else c.sub)
        Column(Modifier.weight(1f)) {
            Say(ThinkLabel, 15f, strong = true, line = 22f / 15f)
            Say(if (on) thinkNote(kind) else if (kind == Kind.article) "这次只提炼，不多想" else "这次只存着，不多想",
                13.5f, color = c.sub, line = 20f / 13.5f)
        }
        TideSwitchTrack(on, enabled)
    }
}
