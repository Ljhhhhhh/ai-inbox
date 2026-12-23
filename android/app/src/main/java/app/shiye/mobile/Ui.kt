package app.shiye.mobile

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.animation.*
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

enum class ThemeMode(val key: String, val label: String) {
    system("system", "跟随系统"),
    light("light", "浅色"),
    dark("dark", "深色");

    companion object {
        fun from(value: String): ThemeMode = entries.firstOrNull { it.key == value } ?: system
    }
}

@Immutable
data class ShiyeColors(
    val pine: Color,
    val onPine: Color,
    val paper: Color,
    /** 只用于品牌标记、光标和「需要你处理」的图形。文字用 [orangeText]。 */
    val orange: Color,
    /** 橙色小字。浅色下加深，在纸面和白卡片上都有 4.5:1；暖色底上的小字用 [rust]。 */
    val orangeText: Color,
    val ink: Color,
    val quiet: Color,
    val moss: Color,
    val composerBar: Color,
    val composerSurface: Color,
    val composerChip: Color,
    val composerBorder: Color,
    val elevated: Color,
    val rule: Color,
    val warm: Color,
    val rust: Color,
    val blue: Color,
    val amber: Color,
    val violet: Color,
    val green: Color,
    val warmRule: Color
)

val LightShiyeColors = ShiyeColors(
    pine = Color(0xFF143E35),
    onPine = Color(0xFFFCFBF6),
    paper = Color(0xFFFCFBF6),
    orange = Color(0xFFDA532B),
    orangeText = Color(0xFFB83F1C),
    ink = Color(0xFF1C302A),
    quiet = Color(0xFF52665E),
    moss = Color(0xFFE3EEE6),
    composerBar = Color(0xFFEFF4F0),
    composerSurface = Color(0xFFFFFFFF),
    composerChip = Color(0xFFEFF3EE),
    composerBorder = Color(0xFFD1DBD2),
    elevated = Color(0xFFFFFFFF),
    rule = Color(0xFFD1DBD2),
    warm = Color(0xFFF7EDE3),
    rust = Color(0xFF9B371E),
    blue = Color(0xFF286095), amber = Color(0xFF925400),
    violet = Color(0xFF725198), green = Color(0xFF24705A),
    warmRule = Color(0xFFEBD3BE)
)

val DarkShiyeColors = ShiyeColors(
    pine = Color(0xFF8CC5B3),
    onPine = Color(0xFF0E241E),
    paper = Color(0xFF111816),
    orange = Color(0xFFEB6F49),
    orangeText = Color(0xFFEB6F49),
    ink = Color(0xFFE6ECE8),
    quiet = Color(0xFF94A8A0),
    moss = Color(0xFF1B2824),
    composerBar = Color(0xFF17221E),
    composerSurface = Color(0xFF1D2A26),
    composerChip = Color(0xFF283933),
    composerBorder = Color(0xFF2F433C),
    elevated = Color(0xFF21302B),
    rule = Color(0xFF2A3B35),
    warm = Color(0xFF33201A),
    rust = Color(0xFFF29579),
    blue = Color(0xFF91C5FC), amber = Color(0xFFF4BA62),
    violet = Color(0xFFC6A7EF), green = Color(0xFF81CDB0),
    warmRule = Color(0xFF5A3326)
)

private val LocalShiyeColors = staticCompositionLocalOf { LightShiyeColors }

val ShiyePalette: ShiyeColors
    @Composable get() = LocalShiyeColors.current

private val shape = RoundedCornerShape(14.dp)
private const val UndoMillis = 4_000L

@Composable
fun ShiyeTheme(darkTheme: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    val colors = if (darkTheme) DarkShiyeColors else LightShiyeColors
    val scheme = if (darkTheme) {
        darkColorScheme(
            primary = colors.pine,
            onPrimary = colors.onPine,
            secondary = colors.quiet,
            primaryContainer = colors.moss,
            onPrimaryContainer = colors.pine,
            secondaryContainer = colors.moss,
            onSecondaryContainer = colors.pine,
            onSecondary = colors.paper,
            background = colors.paper,
            onBackground = colors.ink,
            surface = colors.paper,
            onSurface = colors.ink,
            surfaceVariant = colors.moss,
            onSurfaceVariant = colors.quiet,
            surfaceContainerLowest = colors.paper,
            surfaceContainerLow = colors.moss,
            surfaceContainer = colors.moss,
            surfaceContainerHigh = colors.elevated,
            surfaceContainerHighest = colors.elevated,
            outline = colors.quiet,
            outlineVariant = colors.rule,
            error = colors.rust,
            onError = colors.onPine,
            errorContainer = colors.warm,
            onErrorContainer = colors.rust
        )
    } else {
        lightColorScheme(
            primary = colors.pine,
            onPrimary = colors.onPine,
            secondary = colors.quiet,
            primaryContainer = colors.moss,
            onPrimaryContainer = colors.pine,
            secondaryContainer = colors.moss,
            onSecondaryContainer = colors.pine,
            background = colors.paper,
            onBackground = colors.ink,
            surface = colors.paper,
            onSurface = colors.ink,
            surfaceVariant = colors.moss,
            onSurfaceVariant = colors.quiet,
            surfaceContainerLowest = colors.paper,
            surfaceContainerLow = colors.moss,
            surfaceContainer = colors.moss,
            surfaceContainerHigh = colors.elevated,
            surfaceContainerHighest = colors.elevated,
            outline = colors.quiet,
            outlineVariant = colors.rule,
            error = colors.rust,
            errorContainer = colors.warm,
            onErrorContainer = colors.rust
        )
    }
    CompositionLocalProvider(LocalShiyeColors provides colors) {
        MaterialTheme(
            colorScheme = scheme,
            typography = Typography(
                bodyLarge = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 16.sp, lineHeight = 25.sp),
                bodyMedium = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 15.sp, lineHeight = 23.sp),
                bodySmall = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 13.sp, lineHeight = 19.sp),
                titleMedium = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 15.sp, fontWeight = FontWeight.Medium, lineHeight = 22.sp),
                labelLarge = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            ),
            content = content
        )
    }
}

/** [fold] 从 0 到 1 表示橙色折角向折痕收起的程度，平时是 0。 */
@Composable
fun ShiyeMark(modifier: Modifier = Modifier, fold: () -> Float = { 0f }) {
    val bodyColor = ShiyePalette.pine
    val foldColor = ShiyePalette.orange
    Canvas(modifier) {
        val sx = size.width / 240f
        val sy = size.height / 240f
        fun px(x: Float) = x * sx
        fun py(y: Float) = y * sy

        // 折痕是 (118,28) 到 (202,112) 的斜线，折角内侧的点沿垂直方向向它靠拢。
        val lift = fold().coerceIn(0f, 1f) * 0.72f
        fun inner(x: Float, y: Float): Offset {
            val away = (y - x + 90f) / 2f * lift
            return Offset(px(x + away), py(y - away))
        }
        val flap = Path().apply {
            moveTo(px(118f), py(28f))
            cubicTo(px(158f), py(28f), px(202f), py(72f), px(202f), py(112f))
            val (a, b, tip) = Triple(inner(180f, 113f), inner(148f, 114f), inner(132f, 98f))
            cubicTo(a.x, a.y, b.x, b.y, tip.x, tip.y)
            val (c, d) = inner(116f, 82f) to inner(117f, 50f)
            cubicTo(c.x, c.y, d.x, d.y, px(118f), py(28f))
            close()
        }
        val contour = Path().apply {
            moveTo(px(38f), py(158f))
            lineTo(px(38f), py(68f))
            cubicTo(px(38f), py(44f), px(54f), py(28f), px(78f), py(28f))
            lineTo(px(118f), py(28f))
            cubicTo(px(158f), py(28f), px(202f), py(72f), px(202f), py(112f))
            lineTo(px(202f), py(172f))
            cubicTo(px(202f), py(196f), px(186f), py(212f), px(162f), py(212f))
            lineTo(px(92f), py(212f))
        }
        drawPath(flap, color = foldColor)
        drawPath(
            contour,
            color = bodyColor,
            style = androidx.compose.ui.graphics.drawscope.Stroke(
                width = 22f * sx,
                cap = androidx.compose.ui.graphics.StrokeCap.Round,
                join = androidx.compose.ui.graphics.StrokeJoin.Round
            )
        )
    }
}

@Composable
fun Title(text: String, modifier: Modifier = Modifier, big: Boolean = true, oneLine: Boolean = false) = Text(
    text, modifier.semantics { heading() }, color = ShiyePalette.pine,
    maxLines = if (oneLine) 1 else Int.MAX_VALUE, softWrap = !oneLine, overflow = TextOverflow.Ellipsis,
    style = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Medium,
        fontSize = if (big) 28.sp else 21.sp, lineHeight = if (big) 40.sp else 30.sp)
)

@Composable
fun Meta(text: String, warning: Boolean = false) = if (warning) WarningText(text)
    else Text(text, color = ShiyePalette.quiet, style = MaterialTheme.typography.bodySmall)

@Composable
fun Section(text: String) = Text(text, Modifier.semantics { heading() }, color = ShiyePalette.pine,
    style = MaterialTheme.typography.titleMedium)

@Composable
fun Panel(warning: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    val color by animateColorAsState(if (warning) ShiyePalette.warm else ShiyePalette.moss, tween(FeedbackMillis), label = "panel")
    Surface(color = color, shape = shape, modifier = Modifier.fillMaxWidth().animateContentSize(tween(ExpandMillis))) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp), content = content)
    }
}

@Composable
fun Line() = HorizontalDivider(color = ShiyePalette.rule)

@Composable
fun Primary(label: String, enabled: Boolean = true, busy: Boolean = false, action: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Button(onClick = action, enabled = enabled && !busy, interactionSource = source,
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).pressFeedback(source, enabled && !busy)) {
        BusyIndicator(busy)
        Text(label)
    }
}

@Composable
fun Secondary(label: String, enabled: Boolean = true, action: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    OutlinedButton(onClick = action, enabled = enabled, interactionSource = source,
        modifier = Modifier.heightIn(min = 48.dp).pressFeedback(source, enabled)) {
        AnimatedContent(label, label = "action-label") { Text(it) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun Actions(content: @Composable FlowRowScope.() -> Unit) = FlowRow(
    horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(2.dp), content = content
)

@Composable
fun Field(value: String, update: (String) -> Unit, label: String, lines: Int = 1, secret: Boolean = false) =
    OutlinedTextField(value = value, onValueChange = update, singleLine = lines == 1, minLines = lines,
        visualTransformation = if (secret) androidx.compose.ui.text.input.PasswordVisualTransformation()
            else androidx.compose.ui.text.input.VisualTransformation.None,
        label = { Text(label) }, shape = shape, modifier = Modifier.fillMaxWidth())

@Composable
fun ScrollPage(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp)
        .padding(top = 20.dp, bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(16.dp), content = content)
}

@Composable
private fun Header(title: String, route: String, root: Boolean, back: () -> Unit, go: (String) -> Unit,
                   badge: SyncBadge = SyncBadge.None, welcome: Boolean = false, filter: String = "",
                   counts: Map<String, Int> = emptyMap(), pick: (String) -> Unit = {}, fold: () -> Float = { 0f }) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        if (root) {
            // 窄屏放不下同步小标签，改成设置按钮上的小圆点。
            val narrow = cramped()
            val chip = !narrow && badge != SyncBadge.None
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                // 还没有记录时没有分区可切换，只放品牌。
                if (welcome) Row(Modifier.heightIn(min = 48.dp).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    ShiyeMark(Modifier.size(28.dp), fold)
                    Title("拾页", big = false, oneLine = true)
                } else SectionMenu(route, go, fold,
                    count = if (route == "inbox" && !chip) counts[filter] ?: 0 else null)
                if (chip) {
                    Spacer(Modifier.width(4.dp))
                    SyncChip(badge, short = true) { go("sync") }
                }
            }
            if (route == "inbox" && !welcome) FilterMenu(filter, counts, pick)
            HeaderButton(R.drawable.shiye_search, "搜索与问答") { go("search") }
            val dot = narrow && badge != SyncBadge.None
            Box {
                HeaderButton(R.drawable.shiye_settings, "设置", state = badge.label.takeIf { dot }) { go("sync") }
                if (dot) Box(
                    Modifier.align(Alignment.TopEnd).padding(4.dp).size(12.dp)
                        .background(ShiyePalette.paper, CircleShape).padding(2.dp)
                        .background(if (badge.warning) ShiyePalette.rust else ShiyePalette.orange, CircleShape)
                )
            }
        } else {
            IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回") }
            Text(title, Modifier.weight(1f).semantics { heading() }, fontSize = 17.sp,
                fontWeight = FontWeight.SemiBold, color = ShiyePalette.ink)
        }
    }
    if (!root) Line()
}

/** 顶栏右侧的圆底图标按钮：点击区域 48dp，圆底 40dp。[active] 表示筛选生效。 */
@Composable
internal fun HeaderButton(icon: Int, label: String, active: Boolean = false, state: String? = null, onClick: () -> Unit) {
    val colors = ShiyePalette
    Box(
        Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onClick)
            .semantics {
                contentDescription = label
                if (state != null) stateDescription = state
            },
        contentAlignment = Alignment.Center
    ) {
        Box(Modifier.size(40.dp).background(if (active) colors.pine else colors.composerChip, CircleShape),
            contentAlignment = Alignment.Center) {
            Icon(painterResource(icon), null, Modifier.size(21.dp), tint = if (active) colors.onPine else colors.pine)
        }
    }
}

fun displayTime(value: String, zone: String = "", pattern: String = "M 月 d 日 HH:mm"): String = runCatching {
    val id = if (zone.isBlank()) ZoneId.systemDefault() else ZoneId.of(zone)
    DateTimeFormatter.ofPattern(pattern, Locale.SIMPLIFIED_CHINESE).format(Instant.parse(value).atZone(id))
}.getOrDefault("")

fun openLink(context: Context, value: String): Boolean = runCatching {
    val uri = Uri.parse(value)
    require(uri.scheme in listOf("https", "http"))
    context.startActivity(Intent(Intent.ACTION_VIEW, uri))
}.isSuccess

@Composable
internal fun ShiyeApp(store: Store, network: Network, voice: Voice, quick: QuickCapture, destination: String, request: Int, foreground: Boolean) {
    val context = LocalContext.current
    val revision by store.changes.collectAsState()
    val records = remember(revision) { store.records() }
    val hasRecords = remember(records) { records.any { it.str("deleted_at").isBlank() } }
    val queue = remember(revision) { store.pending() }
    val conflicts = remember(revision) { store.conflictIds() }
    val pendingById = remember(queue) { queue.groupBy { it.target } }
    val paired = remember(revision) { network.paired }
    val everPaired = remember(revision) { network.everPaired }
    val voiceAvailable = remember(revision, paired) { voiceTranscriptionAvailable(store, paired) }
    var route by rememberSaveable { mutableStateOf("inbox") }
    var readingVisit by rememberSaveable { mutableStateOf("") }
    var root by rememberSaveable { mutableStateOf("inbox") }
    var stack by rememberSaveable { mutableStateOf<List<String>>(emptyList()) }
    var returning by remember { mutableStateOf(false) }
    var filter by rememberSaveable { mutableStateOf("") }
    // 首页输入框收起时点开了类型行。
    var pickingKind by rememberSaveable { mutableStateOf(false) }
    var banner by rememberSaveable { mutableStateOf("") }
    val inboxListState = rememberLazyListState()
    // 在待办列表里点了完成、还在撤销期内的那一条；提示条消失后才真正提交。
    var completing by rememberSaveable { mutableStateOf("") }
    // 列表里刚归档的那一条，提示条上给撤销。
    var archived by rememberSaveable { mutableStateOf("") }
    var retiming by rememberSaveable { mutableStateOf("") }
    var primer by rememberSaveable { mutableStateOf("") }
    var online by remember { mutableStateOf(true) }
    val rejected = remember(queue) { queue.any { it.error.isNotBlank() } }
    val syncError = remember(revision) { store.get("sync_error").isNotBlank() }
    var openedGroups by rememberSaveable { mutableStateOf(listOf<String>()) }
    val archiveListState = rememberLazyListState()
    val bookmarksListState = rememberLazyListState()
    val notice = remember { SnackbarHostState() }
    val focus = LocalFocusManager.current
    val updateScope = rememberCoroutineScope()
    var recentId by remember { mutableStateOf("") }
    val fold = remember { Animatable(0f) }
    // 有意不保存：旋转屏幕不重播。
    var folds by remember { mutableIntStateOf(0) }
    LaunchedEffect(folds) { if (folds > 0) foldOnce(fold) }
    fun navigate(next: String, userInitiated: Boolean = true) {
        if (route != next) {
            focus.clearFocus()
            returning = false
            if (next.isSection()) {
                stack = emptyList()
                root = next
            } else {
                stack = stack + route
            }
            if (next.startsWith("detail:")) readingVisit = if (userInitiated) next.substringAfter(':') else ""
            route = next
        }
    }
    val go: (String) -> Unit = { navigate(it) }
    // 换了筛选条件就回到列表顶部。
    val pick: (String) -> Unit = {
        if (filter != it) {
            filter = it
            inboxListState.requestScrollToItem(0)
        }
    }
    val back: () -> Unit = {
        returning = true
        route = stack.lastOrNull() ?: root
        stack = stack.dropLast(1)
    }
    val show: (String) -> Unit = { banner = it }
    val voiceCapture = rememberVoiceCaptureController(voice, store, show)
    val updater = remember(context, store) { UpdateController(context, store, updateScope, show) }
    val sync: () -> Unit = { SyncWorker.enqueue(context) }
    // 确认过时间但手机还不会弹通知时，说明一次。
    val scheduled: (String) -> Unit = { time -> if (needsNotifyPrimer(context, store)) primer = time }
    fun setArchived(id: String, value: Boolean): Boolean {
        val current = store.record(id) ?: return false
        if (current.optBoolean("archived") == value) return false
        store.save(current.copy().put("archived", value))
        sync()
        return true
    }
    val archive: (String) -> Unit = { id -> if (setArchived(id, true)) archived = id }
    val onRowAction: (JSONObject, RecordRowAction) -> Unit = { item, action ->
        val id = item.str("id")
        when (action) {
            RecordRowAction.AddBookmark, RecordRowAction.RemoveBookmark ->
                if (store.setItemFlag(id, ItemFlag.Bookmark, action == RecordRowAction.AddBookmark)) sync()
            RecordRowAction.MarkRead, RecordRowAction.MarkUnread ->
                if (store.setItemFlag(id, ItemFlag.Read, action == RecordRowAction.MarkRead)) sync()
            RecordRowAction.Archive -> archive(id)
            RecordRowAction.Restore -> if (setArchived(id, false)) show("已移回收件箱。")
        }
    }
    fun schedule(id: String, time: String, action: String) {
        val current = store.record(id)?.takeIf { it.openTask() } ?: return
        runCatching { Reminders.update(context, current, action, time, recordZone(current).id) }
            .onSuccess { sync(); scheduled(time) }
            .onFailure { show(it.message ?: "未能设置提醒。") }
    }
    fun commitCompletion() {
        val id = completing
        if (id.isBlank()) return
        completing = ""
        val current = store.record(id)?.takeIf { it.openTask() } ?: return
        runCatching { Reminders.update(context, current, "completed") }.onFailure { show(it.message ?: "未能标为完成。") }
    }
    val complete: (JSONObject) -> Unit = {
        val completingId = it.str("id")
        if (completing != completingId) {
            commitCompletion()
            completing = completingId
        }
    }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) commitCompletion()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(completing) {
        val id = completing
        if (id.isBlank()) return@LaunchedEffect
        val title = store.record(id)?.str("title").orEmpty().let { if (it.length > 16) it.take(16) + "…" else it }
        // 撤销条立即出现，不排在其他提示后面。
        notice.currentSnackbarData?.dismiss()
        val result = kotlinx.coroutines.withTimeoutOrNull(UndoMillis) {
            notice.showSnackbar("已完成「$title」", actionLabel = "撤销", duration = SnackbarDuration.Indefinite)
        }
        if (result == SnackbarResult.ActionPerformed) completing = "" else commitCompletion()
    }
    LaunchedEffect(archived) {
        val id = archived
        if (id.isBlank()) return@LaunchedEffect
        notice.currentSnackbarData?.dismiss()
        val result = kotlinx.coroutines.withTimeoutOrNull(UndoMillis) {
            notice.showSnackbar("已归档，搜索里仍能找到", actionLabel = "撤销", duration = SnackbarDuration.Indefinite)
        }
        if (result == SnackbarResult.ActionPerformed) setArchived(id, false)
        archived = ""
    }
    LaunchedEffect(foreground, queue) {
        while (foreground && queue.isNotEmpty()) {
            online = context.getSystemService(ConnectivityManager::class.java).activeNetwork != null
            delay(3000)
        }
    }
    val starterShared = remember(revision) { store.get(Starter.Shared) == "true" }
    val starter = remember(revision) { store.get(Starter.Key) }
    var shareGuide by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) { Starter.open(context, store, everPaired) }
    LaunchedEffect(starter, starterShared, paired) {
        if (starter == Starter.Active && !Starter.visible(starter, starterShared, paired)) store.set(Starter.Key, Starter.Closed)
    }
    val badge = syncBadge(paired, everPaired, rejected, syncError, queue.isNotEmpty(), online)
    val basePage = route.isSection()
    BackHandler(route != "inbox") { if (basePage) go("inbox") else back() }
    // 收件箱根页面上筛选生效时，返回键先回到「全部」。输入区和录音的返回处理注册得更晚，仍然优先。
    BackHandler(route == "inbox" && hasRecords && filter.isNotBlank()) { pick("") }
    val counts = remember(records) { inboxCounts(records) }
    LaunchedEffect(route) { voiceCapture.abortIfActive() }

    LaunchedEffect(quick.receipt) {
        val receipt = quick.receipt ?: return@LaunchedEffect
        quick.acknowledge()
        if (receipt.remindAt.isNotEmpty()) scheduled(receipt.remindAt)
        if (receipt.needsRepair) show("已保留本机原文。内容含 U+0000，需修正同步稿后上传。")
        else if (receipt.duplicate) show("已有这条记录，本次备注已保留。")
        if (!receipt.duplicate) {
            recentId = receipt.id
            folds++
            val saved = store.record(receipt.id)
            if (filter.isNotBlank() && filter != saved?.str("type")) filter = ""
            inboxListState.requestScrollToItem(0)
        }
    }
    LaunchedEffect(recentId) {
        if (recentId.isNotEmpty()) {
            delay(2800)
            recentId = ""
        }
    }
    LaunchedEffect(request) { if (request > 0 && destination.isNotBlank()) navigate(destination, userInitiated = false) }
    LaunchedEffect(banner) {
        if (banner.isNotBlank()) {
            notice.showSnackbar(banner)
            banner = ""
        }
    }
    LaunchedEffect(foreground) {
        if (foreground) {
            updater.onForegroundResumed()
            updater.check(manual = false)
        }
    }
    LaunchedEffect(foreground, paired) {
        if (foreground && paired) {
            while (true) {
                SyncWorker.enqueue(context)
                delay(8000)
            }
        }
    }

    val head = route.substringBefore(':')
    val id = route.substringAfter(':', "").substringBefore('/')
    val record = records.firstOrNull { it.str("id") == id }
    val redirected = remember(revision, id) { if (id.isBlank()) "" else store.get("redirect:$id") }
    LaunchedEffect(redirected) {
        if (redirected.isNotBlank() && record == null) {
            returning = false
            if (readingVisit == id) readingVisit = redirected
            route = "detail:$redirected"
        }
    }
    val label = when (head) {
        "inbox" -> "收件箱"
        "archive" -> "归档"
        "bookmarks" -> "书签"
        "review" -> "今日回顾"
        "search" -> "搜索与问答"
        "sync", "settings" -> "设置"
        "scan" -> "连接服务器"
        "detail" -> Kind.from(record?.str("type").orEmpty()).label
        "snapshot" -> "原文快照"
        "conversation" -> "本条对话"
        "manual" -> "补充正文"
        "memory" -> "精选知识"
        else -> "拾页"
    }
    val customTopBar = head in listOf("detail", "conversation", "search", "scan")
    Box(Modifier.fillMaxSize()) {
    Scaffold(containerColor = if (route == "scan") DarkShiyeColors.paper else ShiyePalette.paper,
        topBar = {
            if (!customTopBar) {
                Column(Modifier.background(ShiyePalette.paper).statusBarsPadding().onTouchDown { pickingKind = false }) {
                    Header(label, route, basePage, back, go, badge, welcome = route == "inbox" && !hasRecords,
                        filter = filter, counts = counts, pick = pick) { fold.value }
                }
            }
        }
    ) { padding ->
        val topPad = padding.calculateTopPadding()
        val bottomPad = padding.calculateBottomPadding()
        Box(
            Modifier
                .fillMaxSize()
                .padding(top = topPad)
                .then(when {
                    route == "inbox" -> Modifier
                    // 这些页面自己画顶栏并处理底部，只消费掉已经留出的状态栏高度。
                    head == "conversation" -> Modifier.consumeWindowInsets(PaddingValues(top = topPad))
                    else -> Modifier.padding(bottom = bottomPad).consumeWindowInsets(padding).imePadding()
                })
        ) {
            AnimatedContent(
                targetState = pageLayer(route),
                transitionSpec = { pageTransition(pageMotion(initialState, targetState, returning)) },
                label = "page-transition",
                modifier = Modifier.fillMaxSize().onTouchDown { pickingKind = false }
            ) { layer ->
                val targetRoute = if (layer == SectionLayer) root else layer
                val targetHead = targetRoute.substringBefore(':')
                val targetId = targetRoute.substringAfter(':', "").substringBefore('/')
                val targetRecord = records.firstOrNull { it.str("id") == targetId }
                PageSurface(targetRoute, active = targetRoute == route) {
                    when (targetHead) {
                        "inbox", "archive", "bookmarks" -> {
                            val clock = rememberNow()
                            val inbox = targetHead == "inbox"
                            val bookmarks = targetHead == "bookmarks"
                            val alive = records.filter { it.str("deleted_at").isBlank() }
                            val active = alive.filter {
                                if (bookmarks) it.optBoolean("bookmarked") else it.optBoolean("archived") != inbox
                            }
                            // 还没有任何记录时，收件箱就是欢迎页。
                            val first = inbox && !hasRecords
                            val grouped = inbox && filter == Kind.task.name
                            val filtered = active.filter {
                                (filter.isBlank() || !inbox || it.str("type") == filter) &&
                                    !(grouped && it.str("id") == completing)
                            }
                            val all = inbox && filter.isBlank()
                            val attention = remember(all, filtered, completing, clock) {
                                if (all) inboxAttention(filtered, clock, completing)
                                else InboxAttention(emptyList(), 0, filtered)
                            }
                            val attentionIds = remember(attention) { attention.rows.mapTo(hashSetOf()) { it.str("id") } }
                            val status: (JSONObject) -> RecordSync = {
                                recordSync(it, pendingById[it.str("id")].orEmpty(), it.str("id") in conflicts)
                            }
                            val side = Modifier.padding(horizontal = 20.dp)
                            val review = remember(records, revision, clock) { reviewPlan(store, records, clock.toEpochMilli()) }
                            val renderRow: @Composable LazyItemScope.(JSONObject) -> Unit = { item ->
                                Column(Modifier.animateItem(fadeInSpec = tween(FeedbackMillis, delayMillis = 70),
                                    placementSpec = tween(ExpandMillis), fadeOutSpec = tween(100))) {
                                    val itemId = item.str("id")
                                    val shown = if (itemId == completing) item.copy().put("reminder_state", "completed") else item
                                    val discussion = remember(item, revision) {
                                        if (item.str("type") in listOf("idea", "note"))
                                            item.discussionLabel(store.conversationMessages(itemId))
                                        else ""
                                    }
                                    SwipeRow(
                                        archive = if (inbox) ({ archive(itemId) }) else null,
                                        complete = if (item.openTask() && itemId != completing) ({ complete(item) }) else null
                                    ) {
                                        Box(side) {
                                            ItemRow(shown, status(item), recentId == itemId, clock, paired, discussion,
                                                attention = itemId in attentionIds,
                                                onRowAction = { onRowAction(item, it) }) { go("detail:$itemId") }
                                        }
                                    }
                                    Box(side) { Line() }
                                }
                            }
                            LazyColumn(
                                state = when {
                                    inbox -> inboxListState
                                    bookmarks -> bookmarksListState
                                    else -> archiveListState
                                },
                                contentPadding = PaddingValues(top = 4.dp, bottom = if (inbox) bottomPad + 148.dp else 16.dp),
                                modifier = Modifier.fillMaxSize().then(if (inbox) Modifier.imePadding() else Modifier)
                            ) {
                                if (first) item(key = "welcome") {
                                    Box(side) {
                                        Welcome(paired, begin = { kind ->
                                            quick.begin(kind, if (kind == Kind.article && !quick.draft.canSubmit) clipboardLink(context) else "")
                                        }) { go("scan") }
                                    }
                                }
                                if (inbox && !first) {
                                    // 顶部锚点常驻，后来插到最上面的内容才不会被滚出屏幕；未筛选时只有 1dp。
                                    item(key = "filter-chip") {
                                        if (filter.isBlank()) Spacer(Modifier.height(1.dp))
                                        else Box(side) { ActiveFilterChip(Kind.from(filter)) { pick("") } }
                                    }
                                    if (attention.rows.isNotEmpty()) {
                                        item(key = "attention-heading") {
                                            Row(Modifier.padding(start = 24.dp, top = 14.dp, bottom = 2.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                                                Box(Modifier.size(6.dp).clip(CircleShape).background(ShiyePalette.orange))
                                                Text("需要处理", fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                                                    color = ShiyePalette.orangeText)
                                            }
                                        }
                                        items(attention.rows, key = { it.str("id") }, itemContent = renderRow)
                                        if (attention.overflow > 0) item(key = "attention-more") {
                                            TextButton(onClick = { pick(Kind.task.name) }, modifier = side) {
                                                Text("还有 ${attention.overflow} 件")
                                            }
                                        }
                                    }
                                    if (all && Starter.visible(starter, starterShared, paired)) item(key = "starter") {
                                        Box(side.padding(top = 10.dp).animateItem(fadeInSpec = tween(FeedbackMillis), fadeOutSpec = tween(100))) {
                                            StarterSteps(starterShared, paired, share = { shareGuide = true }, connect = { go("scan") }) {
                                                store.set(Starter.Key, Starter.Closed)
                                            }
                                        }
                                    }
                                    // 没有待看的内容就不占位置，从标题菜单仍能进入回顾。
                                    if (all && review.count > 0) item(key = "review-entry") {
                                        Box(side.padding(top = 10.dp)) {
                                            ReviewEntry(if (attention.rows.isEmpty()) review.due.size else 0, review.count,
                                                compact = attention.rows.isNotEmpty()) { go("review") }
                                        }
                                    }
                                }
                                if (!first && filtered.isEmpty()) item(key = "empty-list") {
                                    Box(side.padding(top = 20.dp).animateItem(fadeInSpec = tween(FeedbackMillis, delayMillis = 80),
                                        fadeOutSpec = tween(90))) {
                                        when {
                                            bookmarks -> ListEmpty("还没有书签", "给常看的记录加上书签，就能在这里找到。")
                                            !inbox -> ListEmpty("还没有归档", "在收件箱里左滑一条就能归档。归档后仍能搜到，也能接着聊。")
                                            filter.isNotBlank() -> TypeEmpty(Kind.from(filter)) { quick.begin(it) }
                                            else -> ListEmpty("收件箱清空了", "归档过的记录还在，搜索里能找到，也可以点标题切到「归档」。")
                                        }
                                    }
                                }
                                if (grouped) todoList(
                                    todoSections(filtered, clock), clock,
                                    openedGroups.toSet(),
                                    toggle = { openedGroups = if (it.name in openedGroups) openedGroups - it.name else openedGroups + it.name },
                                    sync = status,
                                    complete = complete,
                                    onRowAction = onRowAction,
                                    confirm = { schedule(it.str("id"), it.str("proposed_at"), "confirmed") },
                                    retime = { retiming = it.str("id") },
                                    open = { go("detail:${it.str("id")}") }
                                )
                                else for ((day, rows) in groupByDay(attention.dated, clock, ZoneId.systemDefault())) {
                                    item(key = "day-$day") {
                                        Text(day, Modifier.padding(start = 24.dp, top = 14.dp, bottom = 2.dp),
                                            fontSize = 12.sp, color = ShiyePalette.quiet, fontWeight = FontWeight.Medium)
                                    }
                                    items(rows, key = { it.str("id") }, itemContent = renderRow)
                                }
                            }
                        }
                        "review" -> ReviewPage(store, network,
                            records.filterNot { it.str("id") == completing }, show, go, sync, scheduled,
                            complete = complete, snooze = { item ->
                                schedule(item.str("id"), Instant.now().plusSeconds(3600).toString(), "rescheduled")
                            })
                        "search" -> SearchPage(store, network, records, revision, show, go, back, sync)
                        "sync", "settings" -> SettingsPage(store, network, updater, records, queue, conflicts, paired, everPaired, show, go, sync)
                        "scan" -> ScanPage(network, show, back = back, manual = { back(); go("sync") }) { sync(); back() }
                        "detail" -> if (targetRecord != null) DetailPage(store, network, voice, targetRecord, queue, revision, show, go, back, sync,
                                badge, archive, scheduled,
                                canMarkRead = foreground && targetRoute == route && readingVisit == targetId,
                                suppressMarkRead = { readingVisit = "" })
                            else Column(Modifier.fillMaxSize()) {
                                Column(Modifier.background(ShiyePalette.paper).statusBarsPadding()) { Header(label, route, false, back, go) }
                                ScrollPage { Meta("这条记录已删除，或尚未同步到本机。") }
                            }
                        "snapshot" -> if (targetRecord != null) SnapshotPage(store, network, targetRecord, targetRoute.substringAfter('/', ""), show)
                        "conversation" -> if (targetRecord != null) ConversationPage(store, network, voice, targetRecord, queue, revision,
                                voiceAvailable, voiceCapture, show, go, back, sync)
                            else Column(Modifier.fillMaxSize()) {
                                Column(Modifier.background(ShiyePalette.paper).statusBarsPadding()) { Header(label, route, false, back, go) }
                                ScrollPage { Meta("这条记录已删除，或尚未同步到本机。") }
                            }
                        "manual" -> if (targetRecord != null) ManualPage(store, targetRecord, show) { sync(); back() }
                        "memory" -> MemoryPage(store, network, targetRecord, targetId, targetRoute.substringAfter('/', ""), revision, show, sync, back)
                    }
                }
            }

            if (route == "inbox") {
                HomeComposer(
                    model = quick,
                    store = store,
                    canThink = everPaired,
                    voiceAvailable = voiceAvailable,
                    voiceCapture = voiceCapture,
                    show = show,
                    modifier = Modifier.align(Alignment.BottomCenter),
                    picking = pickingKind,
                    setPicking = { pickingKind = it }
                )
            }

            SnackbarHost(
                hostState = notice,
                snackbar = { data ->
                    val dark = ShiyePalette.paper == DarkShiyeColors.paper
                    Snackbar(
                        data,
                        shape = shape,
                        containerColor = if (dark) ShiyePalette.elevated else ShiyePalette.ink,
                        contentColor = if (dark) ShiyePalette.ink else ShiyePalette.paper,
                        actionColor = DarkShiyeColors.pine
                    )
                },
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .imePadding()
                    .padding(bottom = if (route == "inbox") 116.dp else if (head == "conversation") 86.dp else 16.dp)
            )
        }
    }
    VoiceRecordingOverlay(voiceCapture)
    UpdateDialog(updater)
    records.firstOrNull { it.str("id") == retiming }?.let { task ->
        TimeSheet(recordZone(task).id, task.str("proposed_at"), confirm = { value ->
            retiming = ""
            schedule(task.str("id"), value, "confirmed")
        }, dismiss = { retiming = "" })
    }
    if (shareGuide) ShareGuide { shareGuide = false }
    if (primer.isNotBlank()) NotifyPrimer(store, primer) { primer = "" }
    }
}

/** 只旁观手指按下，不消费事件，点击和滚动照常。 */
private fun Modifier.onTouchDown(action: () -> Unit): Modifier = pointerInput(Unit) {
    awaitEachGesture {
        awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
        action()
    }
}

@Composable
private fun ReviewEntry(due: Int, total: Int, compact: Boolean, open: () -> Unit) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(12.dp)
    PressScale(Modifier.fillMaxWidth().clip(shape), action = open) {
        Row(
            Modifier.fillMaxWidth().background(colors.composerSurface).border(1.dp, colors.rule, shape)
                .heightIn(min = 44.dp).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(androidx.compose.ui.res.painterResource(R.drawable.shiye_review), null, Modifier.size(18.dp),
                tint = if (compact) colors.quiet else if (due > 0) colors.orange else colors.pine)
            if (compact) Text("今日回顾 · $total 项", Modifier.weight(1f), style = MaterialTheme.typography.labelLarge,
                color = colors.quiet)
            else {
                Text(if (due > 0) "有 $due 件待办到期" else "今日回顾", style = MaterialTheme.typography.labelLarge,
                    color = if (due > 0) colors.orangeText else colors.pine)
                Text("$total 项待看", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall,
                    fontWeight = FontWeight.Medium, color = colors.quiet)
            }
            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = colors.quiet)
        }
    }
}

fun cached(store: Store, key: String): JSONObject =
    runCatching { JSONObject(store.get(key)) }.getOrDefault(JSONObject())
