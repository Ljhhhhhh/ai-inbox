package app.shiye.mobile

import android.view.accessibility.AccessibilityManager
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.PopupProperties

private data class Choice<T>(
    val value: T, val label: String, val icon: Int, val tint: (ShiyeColors) -> androidx.compose.ui.graphics.Color = ShiyeColors::pine
)

private val sections = listOf(
    Choice("inbox", "收件箱", R.drawable.shiye_inbox),
    Choice("review", "今日回顾", R.drawable.shiye_review),
    Choice("archive", "归档", R.drawable.shiye_archive)
)

private val types = listOf(Choice<Kind?>(null, "自动识别", R.drawable.shiye_auto)) +
    Kind.entries.map { Choice<Kind?>(it, it.label, it.icon, it::tint) }

@Composable
internal fun SectionMenu(route: String, go: (String) -> Unit) {
    // Dispose the popup with the old section, including its exit animation and focus.
    key(route) { ChoiceMenu(sections, route, "切换分区", go, heading = true) }
}

@Composable
private fun <T> ChoiceMenu(
    options: List<Choice<T>>, current: T, action: String, select: (T) -> Unit,
    heading: Boolean = false, keepInput: Boolean = false, enabled: Boolean = true
) {
    var expanded by remember { mutableStateOf(false) }
    val item = options.first { it.value == current }
    val angle by animateFloatAsState(if (expanded) 180f else 0f, tween(FeedbackMillis), label = "menu")
    val colors = ShiyePalette
    val tint = item.tint(colors)
    val focusable = !keepInput || LocalContext.current.getSystemService(AccessibilityManager::class.java)?.isTouchExplorationEnabled == true
    BackHandler(expanded && !focusable) { expanded = false }
    Box {
        Row(Modifier.clip(RoundedCornerShape(12.dp))
            .clickable(enabled, onClickLabel = action, role = Role.Button) { expanded = true }
            .heightIn(min = 48.dp).padding(horizontal = 4.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (heading) {
                ShiyeMark(Modifier.size(28.dp))
                Title(item.label, Modifier.weight(1f, fill = false))
            } else {
                Icon(painterResource(item.icon), null, Modifier.size(19.dp), tint = tint)
                Text(item.label, color = tint, style = MaterialTheme.typography.labelLarge)
            }
            Icon(painterResource(R.drawable.shiye_down), null, Modifier.size(18.dp).rotate(angle), tint = colors.pine)
        }
        DropdownMenu(expanded, onDismissRequest = { expanded = false },
            properties = PopupProperties(focusable = focusable),
            shape = RoundedCornerShape(16.dp), containerColor = colors.elevated,
            modifier = Modifier.width(192.dp).padding(horizontal = 6.dp)) {
            options.forEach { option ->
                val active = current == option.value
                DropdownMenuItem(
                    text = { Text(option.label, color = if (active) colors.pine else colors.ink) },
                    leadingIcon = { Icon(painterResource(option.icon), null, Modifier.size(20.dp), tint = option.tint(colors)) },
                    trailingIcon = { if (active) Icon(Icons.Outlined.Check, null, tint = colors.pine) },
                    modifier = Modifier.clip(RoundedCornerShape(10.dp))
                        .then(if (active) Modifier.background(colors.moss) else Modifier)
                        .semantics { selected = active },
                    onClick = {
                        expanded = false
                        if (!active) select(option.value)
                    }
                )
            }
        }
    }
}

@Composable
@OptIn(ExperimentalLayoutApi::class)
internal fun HomeComposer(model: QuickCapture, voice: () -> Unit) {
    val draft = model.draft
    val busy = model.busy
    var focused by remember { mutableStateOf(false) }
    val palette = ShiyePalette
    val outline by animateColorAsState(when {
        model.error.isNotEmpty() -> palette.rust
        focused -> palette.pine
        else -> palette.rule
    }, tween(FeedbackMillis), label = "input-outline")
    val field = RoundedCornerShape(15.dp)
    Column(Modifier.fillMaxWidth().navigationBarsPadding().imePadding()
        .padding(horizontal = 20.dp, vertical = 10.dp)
        .background(palette.moss, RoundedCornerShape(22.dp))
        .padding(horizontal = 12.dp).padding(top = 4.dp, bottom = 12.dp)) {
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            ChoiceMenu(types, draft.kind, "选择记事类型", { model.edit(model.draft.copy(kind = it)) },
                keepInput = focused, enabled = !busy)
            Row(Modifier.clip(RoundedCornerShape(12.dp))
                .toggleable(draft.think, enabled = !busy, role = Role.Switch) { model.edit(model.draft.copy(think = it)) }
                .heightIn(min = 48.dp).padding(start = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("主动思考", color = if (draft.think) palette.pine else palette.ink,
                    style = MaterialTheme.typography.labelLarge)
                Switch(checked = draft.think, onCheckedChange = null, enabled = !busy,
                    colors = SwitchDefaults.colors(checkedTrackColor = palette.pine, checkedThumbColor = palette.onPine,
                        uncheckedTrackColor = palette.quiet.copy(alpha = .36f),
                        uncheckedBorderColor = androidx.compose.ui.graphics.Color.Transparent,
                        uncheckedThumbColor = palette.elevated))
            }
        }
        Row(Modifier.fillMaxWidth().background(palette.elevated, field)
            .border(if (focused) 1.5.dp else 1.dp, outline, field).padding(end = 4.dp),
            verticalAlignment = Alignment.CenterVertically) {
            BasicTextField(
                value = draft.text,
                onValueChange = { model.edit(model.draft.copy(text = it)) },
                modifier = Modifier.weight(1f).onFocusChanged { focused = it.isFocused }
                    .semantics { contentDescription = "记下一件事" }
                    .onPreviewKeyEvent { event ->
                        if (event.key != Key.Enter && event.key != Key.NumPadEnter) false
                        else {
                            if (event.type == KeyEventType.KeyDown && event.nativeKeyEvent.repeatCount == 0) model.submit()
                            true
                        }
                    },
                // Let the composer grow with wrapped text. The fifth line is the
                // comfortable limit above the keyboard, after which Compose keeps
                // the caret visible with vertical scrolling inside the field.
                singleLine = false,
                minLines = 1,
                maxLines = 5,
                textStyle = MaterialTheme.typography.bodyLarge.copy(color = palette.ink),
                cursorBrush = SolidColor(palette.orange),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { model.submit() }, onDone = { model.submit() }),
                decorationBox = { input ->
                    Box(Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(start = 14.dp, end = 4.dp),
                        contentAlignment = Alignment.CenterStart) {
                        if (draft.text.isEmpty()) Text("记下一件事…", color = palette.quiet)
                        input()
                    }
                }
            )
            when {
                busy -> Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                }
                draft.canSubmit -> IconButton(onClick = model::submit) {
                    Icon(painterResource(R.drawable.shiye_up), "创建",
                        Modifier.size(36.dp).background(palette.pine, CircleShape).padding(7.dp), tint = palette.onPine)
                }
                else -> IconButton(onClick = voice) {
                    Icon(painterResource(R.drawable.shiye_mic), "录音", Modifier.size(24.dp), tint = palette.pine)
                }
            }
        }
        if (model.error.isNotEmpty()) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(model.error, Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                    color = palette.rust, style = MaterialTheme.typography.bodySmall)
                if (draft.canSubmit) TextButton(onClick = model::submit) { Text("重试") }
            }
        }
    }
}
