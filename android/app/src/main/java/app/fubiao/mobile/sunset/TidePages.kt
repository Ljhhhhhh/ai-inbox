package app.fubiao.mobile.sunset

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal const val TideTopBarDp = 52f
internal val LocalTideViewportHeight = compositionLocalOf<Dp?> { null }

@Composable
internal fun TidePage(app: AppState, title: String, close: () -> Unit,
                      action: (@Composable RowScope.() -> Unit)? = null,
                      dock: (@Composable () -> Unit)? = null, modifier: Modifier = Modifier,
                      content: @Composable BoxScope.() -> Unit) =
    TideScaffold(app, modifier, header = {
        Row(Modifier.fillMaxWidth().heightIn(min = TideTopBarDp.dp).padding(start = 8.dp, end = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(48.dp).tideClick(action = close).semantics { contentDescription = "返回" },
                contentAlignment = Alignment.Center) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, null, Modifier.size(24.dp), tint = tones.teal) }
            androidx.compose.material3.Text(title, Modifier.weight(1f).semantics { heading() },
                style = sayStyle(18f, tones.ink, line = 25f / 18f).copy(fontWeight = FontWeight.SemiBold))
            action?.invoke(this)
        }
    }, dock = dock, content = content)

@Composable
internal fun ReadFrame(app: AppState, dock: (@Composable () -> Unit)? = null, modifier: Modifier = Modifier,
                       overlay: @Composable BoxScope.() -> Unit = {}, edgeToEdgeTop: Boolean = false,
                       content: @Composable BoxScope.() -> Unit) =
    TideScaffold(app, modifier, dock = dock, overlay = overlay, edgeToEdgeTop = edgeToEdgeTop, content = content)

@Composable
internal fun TideScaffold(app: AppState, modifier: Modifier = Modifier,
                          header: (@Composable () -> Unit)? = null, dock: (@Composable () -> Unit)? = null,
                          overlay: @Composable BoxScope.() -> Unit = {}, edgeToEdgeTop: Boolean = false,
                          content: @Composable BoxScope.() -> Unit) =
    Box(modifier.fillMaxSize().background(tones.paper)) {
        val bottom = WindowInsets.ime.union(WindowInsets.navigationBars).only(WindowInsetsSides.Bottom)
        var dockHeight by remember { mutableIntStateOf(0) }
        Column(Modifier.fillMaxSize().windowInsetsPadding(
            WindowInsets.statusBars.union(WindowInsets.displayCutout).only(
                if (edgeToEdgeTop) WindowInsetsSides.Horizontal else WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
            header?.invoke()
            BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().clipToBounds()
                .then(if (dock == null) Modifier.windowInsetsPadding(bottom) else Modifier)) {
                CompositionLocalProvider(LocalTideViewportHeight provides maxHeight) {
                    Box(Modifier.fillMaxSize(), content = content)
                }
            }
            if (dock != null) Box(Modifier.fillMaxWidth().windowInsetsPadding(bottom)) {
                Box(Modifier.onSizeChanged { dockHeight = it.height }) { dock() }
            }
        }
        PageToast(app, Modifier.align(Alignment.BottomCenter).windowInsetsPadding(bottom)
            .offset { IntOffset(0, if (dock == null) 0 else -dockHeight) }
            .padding(horizontal = 14.dp, vertical = 4.dp))
        overlay()
    }

@Composable
internal fun PageToast(app: AppState, modifier: Modifier = Modifier) {
    val receipt = app.receipt
    val travel = with(LocalDensity.current) { 14.dp.roundToPx() }
    // 退出期间继续绘制同一条回执，旧回执的动作只在它仍有效时调用。
    val last = remember { androidx.compose.runtime.mutableStateOf<Receipt?>(null) }
    if (receipt != null) androidx.compose.runtime.SideEffect { last.value = receipt }
    val active = rememberUpdatedState(receipt)
    AnimatedVisibility(visible = receipt != null && !(receipt.voice != null && app.landing), modifier = modifier,
        enter = slideInVertically(tween(210, easing = EaseOut)) { travel } + fadeIn(tween(210)),
        exit = slideOutVertically(tween(260, easing = EaseIn)) { travel } + fadeOut(tween(260))) {
        val shown = receipt ?: last.value ?: return@AnimatedVisibility
        val voice = shown.voice
        if (voice != null) VoiceToast(voice, rethink = { if (active.value === shown) app.rethink(voice) },
            undo = shown.act?.let { action -> {
                if (active.value === shown) {
                    voice.undoing = true
                    app.receipt = null
                    action()
                }
            } })
        else TideToast(shown, act = shown.act?.let { action -> {
            if (active.value === shown) { app.receipt = null; action() }
        } })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TideSheet(title: String, close: () -> Unit, modifier: Modifier = Modifier,
                       dismissible: Boolean = true, content: @Composable ColumnScope.() -> Unit) {
    val c = tones
    val screen = LocalConfiguration.current.screenHeightDp.dp
    val nav = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val maxContentHeight = (screen * .85f - nav - 22.dp).coerceAtLeast(48.dp)
    val canDismiss by rememberUpdatedState(dismissible)
    ModalBottomSheet(onDismissRequest = { if (canDismiss) close() }, modifier = modifier,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true,
            confirmValueChange = { canDismiss || it != SheetValue.Hidden }),
        containerColor = c.raised, scrimColor = c.scrim, tonalElevation = 0.dp,
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        dragHandle = {
            Box(Modifier.padding(top = 10.dp, bottom = 8.dp).size(40.dp, 4.dp).background(c.grab, CircleShape))
        }) {
        TideBars(c.dark)
        Column(Modifier.fillMaxWidth().heightIn(max = maxContentHeight).verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (title.isNotBlank()) androidx.compose.material3.Text(title, Modifier.semantics { heading() },
                style = sayStyle(20f, c.ink, line = 1.5f).copy(fontWeight = FontWeight.SemiBold, lineHeight = 30.sp))
            content()
        }
    }
}
