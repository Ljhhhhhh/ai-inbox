package app.shiye.mobile

import android.Manifest
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * 「还可以试试」三步卡片的状态，存在本机。只有全新安装、看到过欢迎页、并在本机收下第一条的人才会看到；
 * 关闭或三步都完成后永不再现。
 */
internal object Starter {
    const val Key = "starter_steps"
    const val Shared = "starter_shared"
    const val Welcomed = "welcomed"
    const val Active = "active"
    const val Closed = "closed"

    /** 打开应用时判断一次；已经有结论的不再改。 */
    fun opened(saved: String, freshInstall: Boolean, hasRecords: Boolean, everPaired: Boolean): String = when {
        saved.isNotBlank() -> saved
        freshInstall && !hasRecords && !everPaired -> Welcomed
        else -> Closed
    }

    /** 本机收下一条新记录之后。[others] 表示此前已经有别的记录，例如从服务器同步来的。 */
    fun captured(saved: String, others: Boolean): String = when {
        saved != Welcomed -> saved
        others -> Closed
        else -> Active
    }

    fun visible(saved: String, shared: Boolean, paired: Boolean): Boolean = saved == Active && !(shared && paired)

    fun open(context: Context, store: Store, everPaired: Boolean) {
        val saved = store.get(Key)
        if (saved.isNotBlank()) return
        // 覆盖安装过的一定是老用户。
        val fresh = runCatching {
            context.packageManager.getPackageInfo(context.packageName, 0).let { it.firstInstallTime == it.lastUpdateTime }
        }.getOrDefault(false)
        store.set(Key, opened(saved, fresh, store.records().isNotEmpty(), everPaired))
    }
}

/** 剪贴板里的第一个链接；没有就返回空。只在用户点了「粘贴一个链接」后调用。 */
internal fun clipboardLink(context: Context): String = runCatching {
    val clip = context.getSystemService(ClipboardManager::class.java).primaryClip
    val item = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)
    Capture.link(item?.text?.toString() ?: item?.uri?.toString().orEmpty())
}.getOrDefault("")

/** 右下角带远山的主卡。系统字体放大后留白不够，只留渐变底色。 */
@Composable
private fun HillCard(clearance: Dp = 60.dp, content: @Composable ColumnScope.() -> Unit) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(20.dp)
    val hills = LocalDensity.current.fontScale <= 1.15f
    Box(
        Modifier.fillMaxWidth().clip(shape)
            .background(Brush.verticalGradient(listOf(colors.composerSurface, lerp(colors.composerSurface, colors.moss, .4f))))
            .border(1.dp, colors.rule, shape)
    ) {
        if (hills) DistantHills(true, Modifier.matchParentSize().padding(1.dp))
        Column(Modifier.fillMaxWidth().padding(start = 18.dp, end = 18.dp, top = 18.dp, bottom = if (hills) clearance else 18.dp),
            content = content)
    }
}

/** 还没有任何记录时的收件箱：点一个入口就能收下第一条。 */
@Composable
internal fun Welcome(paired: Boolean, begin: (Kind) -> Unit, connect: () -> Unit) {
    val colors = ShiyePalette
    Column(Modifier.fillMaxWidth().padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        HillCard {
            ShiyeMark(Modifier.size(48.dp))
            Spacer(Modifier.height(12.dp))
            Text("看到什么，\n先收进来", Modifier.semantics { heading() }, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold,
                fontSize = 26.sp, lineHeight = 36.sp, color = colors.pine)
            Spacer(Modifier.height(6.dp))
            Meta("之后再决定读、做，还是丢掉。")
        }
        Text("点一个，收下第一条", Modifier.padding(start = 2.dp, top = 4.dp), fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold, color = colors.quiet)
        WelcomeEntry(Kind.article, "粘贴一个链接", "留着以后读", begin)
        WelcomeEntry(Kind.idea, "记一个想法", "一句话就够", begin)
        WelcomeEntry(Kind.task, "记一件待办", "明天下午三点交清单", begin)
        if (!paired) TextButton(connect, Modifier.align(Alignment.CenterHorizontally).heightIn(min = 48.dp)) {
            Text("连接服务器，多设备同步", fontSize = 13.sp, color = colors.quiet)
            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = colors.quiet)
        }
    }
}

@Composable
private fun WelcomeEntry(kind: Kind, title: String, hint: String, begin: (Kind) -> Unit) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(16.dp)
    PressScale(Modifier.fillMaxWidth().clip(shape), action = { begin(kind) }) {
        Row(
            Modifier.fillMaxWidth().background(colors.composerSurface).border(1.dp, colors.rule, shape)
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            TypeTile(kind)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
                Text(hint, fontSize = 12.sp, lineHeight = 17.sp, color = colors.quiet)
            }
        }
    }
}

/** 收下第一条之后，列表上方的三步卡片。 */
@Composable
internal fun StarterSteps(shared: Boolean, paired: Boolean, share: () -> Unit, connect: () -> Unit, close: () -> Unit) {
    HillCard(clearance = 46.dp) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("收下了，还可以试试", Modifier.weight(1f).semantics { heading() }, fontFamily = FontFamily.Serif,
                fontWeight = FontWeight.Bold, fontSize = 18.sp, lineHeight = 26.sp, color = ShiyePalette.pine)
            IconButton(close, Modifier.offset(x = 10.dp, y = (-6).dp)) {
                Icon(Icons.Outlined.Close, "关闭，不再显示", Modifier.size(18.dp), tint = ShiyePalette.quiet)
            }
        }
        StarterStep("收下第一条", true) {}
        StarterStep("从其他应用分享一条", shared, share)
        StarterStep("连接服务器，多设备同步", paired, connect)
    }
}

@Composable
private fun StarterStep(label: String, done: Boolean, action: () -> Unit) {
    val colors = ShiyePalette
    Row(
        // 宽度只到文字为止，不盖住右侧的暖日。
        Modifier.clip(RoundedCornerShape(10.dp))
            .then(if (done) Modifier.semantics(mergeDescendants = true) { stateDescription = "已完成" }
                else Modifier.clickable(role = Role.Button, onClick = action))
            .heightIn(min = if (done) 36.dp else 44.dp).padding(end = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        if (done) Box(contentAlignment = Alignment.Center) {
            Icon(painterResource(R.drawable.shiye_task_done), null, Modifier.size(20.dp), tint = colors.green)
            Icon(painterResource(R.drawable.shiye_task_check), null, Modifier.size(20.dp), tint = colors.composerSurface)
        } else Box(Modifier.size(20.dp).padding(1.dp).border(1.6.dp, colors.quiet, CircleShape))
        Text(label, Modifier.weight(1f, fill = false), fontSize = 14.sp, lineHeight = 20.sp,
            color = if (done) colors.quiet else colors.ink, fontWeight = if (done) FontWeight.Normal else FontWeight.Medium)
        if (!done) Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(16.dp), tint = colors.quiet)
    }
}

/** 怎么从别的应用分享进来。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ShareGuide(close: () -> Unit) {
    val colors = ShiyePalette
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = colors.paper) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text("从其他应用分享一条", Modifier.semantics { heading() }, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold,
                fontSize = 20.sp, color = colors.pine)
            listOf("在浏览器、相册或其他应用里，打开想留下的内容", "点「分享」，在列表里选「拾页」", "选好类型，点保存")
                .forEachIndexed { index, text ->
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text("${index + 1}", fontSize = 14.sp, lineHeight = 22.sp, fontWeight = FontWeight.Bold, color = colors.pine)
                        Text(text, fontSize = 14.sp, lineHeight = 22.sp, color = colors.ink)
                    }
                }
            Meta("列表里没看到拾页时，点「更多」找一找。")
            Button(close, Modifier.fillMaxWidth().heightIn(min = 50.dp)) { Text("知道了") }
        }
    }
}

/** 某个类型下还没有记录：说明、示例和一个直接开始的按钮。 */
@Composable
internal fun TypeEmpty(kind: Kind, begin: (Kind) -> Unit) {
    val (title, example, action) = when (kind) {
        Kind.task -> Triple("还没有待办", "例如「明天下午三点交清单」，会帮你记下时间。", "记一件待办")
        Kind.idea -> Triple("还没有想法", "例如「周报可以只写三行」，一句话就够。", "记一个想法")
        Kind.article -> Triple("还没有要读的", "例如一篇想晚点再看的文章，把链接存下来。", "存一个链接")
        Kind.note -> Triple("还没有笔记", "例如「会议室投影要按两次电源」，留着以后查。", "写一条笔记")
    }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Title(title, big = false)
        Meta(example)
        FilledTonalButton({ begin(kind) }, Modifier.padding(top = 4.dp).heightIn(min = 48.dp)) {
            Icon(painterResource(kind.icon), null, Modifier.size(18.dp), tint = kind.tint(ShiyePalette))
            Spacer(Modifier.width(8.dp))
            Text(action)
        }
    }
}

/** 收件箱清空，或归档为空。 */
@Composable
internal fun ListEmpty(title: String, hint: String) = HillCard {
    Text(title, Modifier.semantics { heading() }, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 20.sp,
        lineHeight = 28.sp, color = ShiyePalette.pine)
    Spacer(Modifier.height(6.dp))
    Meta(hint)
    Spacer(Modifier.height(10.dp))
}

private const val PrimerDismissed = "notify_primer_dismissed"

/** 手机还不会弹通知，且用户没有表示过只在应用里看。 */
internal fun needsNotifyPrimer(context: Context, store: Store): Boolean =
    !Reminders.canNotify(context) && store.get(PrimerDismissed) != "true"

/** 确认提醒时间后解释一次为什么要通知权限，再交给系统弹框。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun NotifyPrimer(store: Store, time: String, close: () -> Unit) {
    val context = LocalContext.current
    val colors = ShiyePalette
    val settings = {
        context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
    }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        Reminders.refresh(context)
        SyncWorker.enqueue(context)
        close()
    }
    val asked = store.get("notify_permission_asked") == "true"
    val at = instantOf(time)?.let { TodoTime.short(it, java.time.Instant.now(), java.time.ZoneId.systemDefault()) }
    fun later() {
        store.set(PrimerDismissed, "true")
        close()
    }
    ModalBottomSheet(onDismissRequest = ::later, containerColor = colors.paper) {
        Column(Modifier.fillMaxWidth().padding(start = 24.dp, end = 24.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Box(Modifier.size(48.dp).clip(RoundedCornerShape(14.dp)).background(colors.moss), contentAlignment = Alignment.Center) {
                Icon(painterResource(R.drawable.shiye_bell), null, Modifier.size(22.dp), tint = colors.pine)
            }
            Text("到点要弹通知吗？", fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 20.sp, color = colors.pine)
            Text("时间已确认。打开通知权限后，${at?.plus(" ") ?: "到点时"}手机会提醒你；不打开则只在应用里能看到。",
                fontSize = 14.sp, lineHeight = 22.sp, color = colors.quiet)
            Button({
                // 系统权限框只在第一次或仍可询问时出现，其余情况直接打开通知设置。
                if (Build.VERSION.SDK_INT >= 33 && !asked) {
                    store.set("notify_permission_asked", "true")
                    request.launch(Manifest.permission.POST_NOTIFICATIONS)
                } else {
                    settings()
                    close()
                }
            }, Modifier.fillMaxWidth().heightIn(min = 50.dp)) { Text("打开通知") }
            TextButton(::later, Modifier.align(Alignment.CenterHorizontally).heightIn(min = 48.dp)) {
                Text("暂时只在应用内看", color = colors.quiet)
            }
        }
    }
}
