package app.shiye.mobile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.*
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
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
    val orange: Color,
    val ink: Color,
    val quiet: Color,
    val moss: Color,
    val composerBar: Color,
    val elevated: Color,
    val rule: Color,
    val warm: Color,
    val rust: Color,
    val blue: Color,
    val amber: Color,
    val violet: Color,
    val green: Color
)

val LightShiyeColors = ShiyeColors(
    pine = Color(0xFF143E35),
    onPine = Color(0xFFFCFBF6),
    paper = Color(0xFFFCFBF6),
    orange = Color(0xFFDA532B),
    ink = Color(0xFF1C302A),
    quiet = Color(0xFF52665E),
    moss = Color(0xFFE3EEE6),
    composerBar = Color(0xFFEFF4F0),
    elevated = Color(0xFFFFFFFF),
    rule = Color(0xFFD1DBD2),
    warm = Color(0xFFF7EDE3),
    rust = Color(0xFF9B371E),
    blue = Color(0xFF286095), amber = Color(0xFF925400),
    violet = Color(0xFF725198), green = Color(0xFF24705A)
)

val DarkShiyeColors = ShiyeColors(
    pine = Color(0xFF8CC5B3),
    onPine = Color(0xFF0E241E),
    paper = Color(0xFF111816),
    orange = Color(0xFFEB6F49),
    ink = Color(0xFFE6ECE8),
    quiet = Color(0xFF94A8A0),
    moss = Color(0xFF1B2824),
    composerBar = Color(0xFF17221E),
    elevated = Color(0xFF21302B),
    rule = Color(0xFF2A3B35),
    warm = Color(0xFF33201A),
    rust = Color(0xFFF29579),
    blue = Color(0xFF91C5FC), amber = Color(0xFFF4BA62),
    violet = Color(0xFFC6A7EF), green = Color(0xFF81CDB0)
)

private val LocalShiyeColors = staticCompositionLocalOf { LightShiyeColors }

val ShiyePalette: ShiyeColors
    @Composable get() = LocalShiyeColors.current

private val shape = RoundedCornerShape(14.dp)

@Composable
fun ShiyeTheme(darkTheme: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    val colors = if (darkTheme) DarkShiyeColors else LightShiyeColors
    val scheme = if (darkTheme) {
        darkColorScheme(
            primary = colors.pine,
            onPrimary = colors.onPine,
            secondary = colors.quiet,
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
                bodyLarge = TextStyle(fontSize = 16.sp, lineHeight = 26.sp),
                bodyMedium = TextStyle(fontSize = 15.sp, lineHeight = 23.sp),
                bodySmall = TextStyle(fontSize = 13.sp, lineHeight = 20.sp),
                titleMedium = TextStyle(fontSize = 16.sp, fontWeight = FontWeight.SemiBold, lineHeight = 24.sp),
                labelLarge = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            ),
            content = content
        )
    }
}

@Composable
fun ShiyeMark(modifier: Modifier = Modifier) {
    val bodyColor = ShiyePalette.pine
    val foldColor = ShiyePalette.orange
    Canvas(modifier) {
        val sx = size.width / 240f
        val sy = size.height / 240f
        fun px(x: Float) = x * sx
        fun py(y: Float) = y * sy

        val flap = Path().apply {
            moveTo(px(118f), py(28f))
            cubicTo(px(158f), py(28f), px(202f), py(72f), px(202f), py(112f))
            cubicTo(px(180f), py(113f), px(148f), py(114f), px(132f), py(98f))
            cubicTo(px(116f), py(82f), px(117f), py(50f), px(118f), py(28f))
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
fun Title(text: String, modifier: Modifier = Modifier, big: Boolean = true) = Text(
    text, modifier.semantics { heading() }, color = ShiyePalette.pine,
    style = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Medium,
        fontSize = if (big) 28.sp else 21.sp, lineHeight = if (big) 40.sp else 30.sp)
)

@Composable
fun Meta(text: String, warning: Boolean = false) = Text(text, color = if (warning) ShiyePalette.rust else ShiyePalette.quiet,
    style = MaterialTheme.typography.bodySmall)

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
private fun Header(title: String, route: String, root: Boolean, back: () -> Unit, go: (String) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        if (root) {
            Box(Modifier.weight(1f)) { SectionMenu(route, go) }
            IconButton({ go("search") }) { Icon(Icons.Outlined.Search, "搜索与问答") }
            IconButton({ go("sync") }) { Icon(Icons.Outlined.Settings, "同步与缓存") }
        } else {
            IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回") }
            Title(title, Modifier.weight(1f), big = false)
        }
    }
    Line()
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
    val queue = remember(revision) { store.pending() }
    val conflicts = remember(revision) { store.conflictIds() }
    val pendingById = remember(queue) { queue.groupBy { it.target } }
    val paired = remember(revision) { network.paired }
    var route by rememberSaveable { mutableStateOf("inbox") }
    var root by rememberSaveable { mutableStateOf("inbox") }
    var stack by rememberSaveable { mutableStateOf<List<String>>(emptyList()) }
    var returning by remember { mutableStateOf(false) }
    var filter by rememberSaveable { mutableStateOf("") }
    var banner by rememberSaveable { mutableStateOf("") }
    val inboxListState = rememberLazyListState()
    val archiveListState = rememberLazyListState()
    val notice = remember { SnackbarHostState() }
    val focus = LocalFocusManager.current
    var recentId by remember { mutableStateOf("") }
    val go: (String) -> Unit = { next ->
        if (route != next) {
            focus.clearFocus()
            returning = false
            if (next.isSection()) {
                stack = emptyList()
                root = next
            } else {
                stack = stack + route
            }
            route = next
        }
    }
    val back: () -> Unit = {
        returning = true
        route = stack.lastOrNull() ?: root
        stack = stack.dropLast(1)
    }
    val show: (String) -> Unit = { banner = it }
    val sync: () -> Unit = { SyncWorker.enqueue(context) }
    val basePage = route.isSection()
    BackHandler(route != "inbox") { if (basePage) go("inbox") else back() }

    LaunchedEffect(quick.receipt) {
        val receipt = quick.receipt ?: return@LaunchedEffect
        quick.acknowledge()
        if (receipt.needsRepair) show("已保留本机原文。内容含 U+0000，需修正同步稿后上传。")
        else if (receipt.duplicate) show("已有这条记录，本次备注已保留。")
        if (!receipt.duplicate) {
            recentId = receipt.id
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
    LaunchedEffect(request) { if (request > 0 && destination.isNotBlank()) go(destination) }
    LaunchedEffect(banner) {
        if (banner.isNotBlank()) {
            notice.showSnackbar(banner)
            banner = ""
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
            route = "detail:$redirected"
        }
    }
    val label = when (head) {
        "inbox" -> "收件箱"
        "archive" -> "归档"
        "review" -> "今日回顾"
        "capture", "voice" -> if (head == "voice") "语音收录" else "随手记"
        "search" -> "搜索与问答"
        "sync" -> "同步与缓存"
        "settings" -> "提醒设置"
        "detail" -> Kind.from(record?.str("type").orEmpty()).label
        "snapshot" -> "原文快照"
        "conversation" -> if (record?.str("skill") == "grill_me") "Grill Me" else "本条对话"
        "manual" -> "补充正文"
        "memory" -> "精选知识"
        else -> "拾页"
    }
    val voiceHold = remember { VoiceHoldState() }
    Box(Modifier.fillMaxSize()) {
    Scaffold(containerColor = ShiyePalette.paper, snackbarHost = { SnackbarHost(notice) },
        topBar = {
            Column(Modifier.background(ShiyePalette.paper).statusBarsPadding()) {
                Header(label, route, basePage, back, go)
            }
        },
        bottomBar = {
            if (route == "inbox") HomeComposer(quick, store, voice, voiceHold, show) { go("voice") }
        }
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding()) {
            AnimatedContent(
                targetState = pageLayer(route),
                transitionSpec = { pageTransition(pageMotion(initialState, targetState, returning)) },
                label = "page-transition",
                modifier = Modifier.fillMaxSize()
            ) { layer ->
                val targetRoute = if (layer == SectionLayer) root else layer
                val targetHead = targetRoute.substringBefore(':')
                val targetId = targetRoute.substringAfter(':', "").substringBefore('/')
                val targetRecord = records.firstOrNull { it.str("id") == targetId }
                PageSurface(targetRoute, active = targetRoute == route) {
                    when (targetHead) {
                        "inbox", "archive" -> {
                            val active = records.filter { it.optBoolean("archived") == (targetHead == "archive") && it.str("deleted_at").isBlank() }
                            LazyColumn(state = if (targetHead == "archive") archiveListState else inboxListState,
                                contentPadding = PaddingValues(horizontal = 24.dp, vertical = 12.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                if (targetHead == "inbox") {
                                    item {
                                        FilterStrip(filter, active.size) { filter = it }
                                    }
                                    item {
                                        val undated = active.count { it.str("type") == "task" && it.str("reminder_state") in
                                            listOf("unscheduled", "proposed") }
                                        val due = active.count { it.active() && (epoch(it.str("remind_at")) ?: Long.MAX_VALUE) <= System.currentTimeMillis() }
                                        val reviewCount = remember(revision) { cached(store, "review").objects("cards").count { it.str("kind") == "relation" } }
                                        PressScale(Modifier.fillMaxWidth(), action = { go("review") }) {
                                            Surface(color = ShiyePalette.moss, shape = shape, modifier = Modifier.fillMaxWidth()) {
                                                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                                                    Icon(androidx.compose.ui.res.painterResource(R.drawable.shiye_review), null, tint = ShiyePalette.pine)
                                                    Spacer(Modifier.width(12.dp))
                                                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                                        Section(if (due > 0) "有 $due 件待办到期" else "今日回顾")
                                                        Meta(if (undated + reviewCount > 0) "$undated 条无日期或待确认事项 · $reviewCount 个关联发现" else "查看待处理的事项和关联")
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                val filtered = active.filter { filter.isBlank() || targetHead == "archive" || it.str("type") == filter }
                                if (filtered.isEmpty()) item(key = "empty-list") {
                                    Column(Modifier.animateItem(fadeInSpec = tween(FeedbackMillis, delayMillis = 80),
                                        fadeOutSpec = tween(90)).padding(vertical = 28.dp),
                                        verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                        val (title, hint) = when {
                                            targetHead == "archive" -> "还没有归档记录" to "归档后仍可搜索并继续对话。"
                                            active.isNotEmpty() -> "这个分类下还没有记录" to "切回「全部」查看其他记录。"
                                            else -> "这里还没有记录" to "用系统分享收下链接，或记下一件事。"
                                        }
                                        Title(title, big = false)
                                        Meta(hint)
                                    }
                                }
                                items(filtered, key = { it.str("id") }) { item ->
                                    Column(Modifier.animateItem(fadeInSpec = tween(FeedbackMillis, delayMillis = 70),
                                        placementSpec = tween(ExpandMillis), fadeOutSpec = tween(100))) {
                                        val itemId = item.str("id")
                                        val status = recordSync(item, pendingById[itemId].orEmpty(), itemId in conflicts)
                                        ItemRow(item, status, recentId == itemId) { go("detail:$itemId") }
                                    }
                                }
                            }
                        }
                        "capture", "voice" -> CapturePage(store, voice, targetHead == "voice", targetRoute == route, show) { newId ->
                            sync()
                            if (route == targetRoute) go("detail:$newId")
                        }
                        "review" -> ReviewPage(store, network, records, show, go, sync)
                        "search" -> SearchPage(store, network, records, revision, show, go, sync)
                        "sync" -> SyncPage(store, network, queue, conflicts, paired, show, go, sync)
                        "settings" -> NotificationPage(records, sync)
                        "detail" -> if (targetRecord != null) DetailPage(store, network, voice, targetRecord, queue, revision, show, go, sync)
                            else ScrollPage { Meta("这条记录已删除，或尚未同步到本机。") }
                        "snapshot" -> if (targetRecord != null) SnapshotPage(store, network, targetRecord, targetRoute.substringAfter('/', ""), show)
                        "conversation" -> if (targetRecord != null) ConversationPage(store, network, targetRecord, queue, revision, show, go, sync)
                        "manual" -> if (targetRecord != null) ManualPage(store, targetRecord, show) { sync(); back() }
                        "memory" -> MemoryPage(store, network, targetRecord, targetId, targetRoute.substringAfter('/', ""), revision, show, sync, back)
                    }
                }
            }
        }
    }
    VoiceHoldOverlay(voiceHold)
    }
}

@Composable
fun FilterStrip(selected: String, total: Int, change: (String) -> Unit) =
    FilterTabs(listOf("" to "全部 $total", "article" to "阅读", "idea" to "想法", "task" to "待办"),
        selected, select = change)

fun cached(store: Store, key: String): JSONObject =
    runCatching { JSONObject(store.get(key)) }.getOrDefault(JSONObject())

@Composable
fun NotificationPage(records: List<JSONObject>, sync: () -> Unit) {
    val context = LocalContext.current
    var canNotify by remember { mutableStateOf(Reminders.canNotify(context)) }
    var canExact by remember { mutableStateOf(Reminders.canExact(context)) }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current
    DisposableEffect(lifecycle) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
                canNotify = Reminders.canNotify(context)
                canExact = Reminders.canExact(context)
            }
        }
        lifecycle.lifecycle.addObserver(observer)
        onDispose { lifecycle.lifecycle.removeObserver(observer) }
    }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        canNotify = Reminders.canNotify(context)
        Reminders.refresh(context)
        sync()
    }
    ScrollPage {
        Title(if (canNotify) "系统通知已开启" else "目前只在应用内提醒")
        Panel(!canNotify) {
            Text(if (canNotify) "到时会在手机上提示已登记的事项。" else "系统通知已关闭。到时仍能在收件箱看到待办，手机不会弹出通知。")
            if (!canExact) Meta("准时提醒权限关闭，已开启通知的事项只会登记近似时间。", true)
        }
        val next = records.filter { it.active() && (epoch(it.str("remind_at")) ?: 0) > System.currentTimeMillis() }
            .minByOrNull { it.str("remind_at") }
        if (next != null) {
            Section("下一条提醒")
            Text(next.str("title"))
            Meta(displayTime(next.str("remind_at"), next.str("timezone")) + " · " + next.str("timezone"))
        }
        if (!canNotify && Build.VERSION.SDK_INT >= 33) Primary("开启通知") {
            request.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
        Secondary("前往系统通知设置") {
            context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
        }
        if (!canExact && Build.VERSION.SDK_INT >= 31) Secondary("设置准时提醒权限") {
            context.startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:${context.packageName}")))
        }
        if (!canNotify) Meta("开启通知后，已确认的事项无需重建。")
    }
}
