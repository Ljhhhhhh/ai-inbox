package app.shiye.mobile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.vectorResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** 零记录时的收件箱：直接教三种收法。 */
@Composable
internal fun Welcome(paired: Boolean, scan: () -> Unit) {
    val colors = ShiyePalette
    Column(Modifier.fillMaxWidth().padding(top = 24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Title("看到什么，先收进来")
        Meta("之后再决定读、做，还是丢掉。")
        WelcomeCard(ImageVector.vectorResource(R.drawable.shiye_share), "在任何应用里点「分享」", "选拾页，链接、文字、图片和文件都能收")
        WelcomeCard(Icons.Outlined.Add, "在下面直接写一句", "想法、待办、笔记都从这里记")
        if (!paired) {
            WelcomeCard(ImageVector.vectorResource(R.drawable.shiye_scan), "连接你的服务器", "多设备同步，并获得提炼和问答")
            FilledTonalButton(scan, Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text("扫码连接服务器") }
        }
    }
}

@Composable
private fun WelcomeCard(icon: ImageVector, title: String, hint: String) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(16.dp)
    Row(
        Modifier.fillMaxWidth().clip(shape).background(colors.composerSurface).border(1.dp, colors.rule, shape).padding(14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Box(Modifier.size(40.dp).clip(RoundedCornerShape(12.dp)).background(colors.moss), contentAlignment = Alignment.Center) {
            Icon(icon, null, Modifier.size(20.dp), tint = colors.pine)
        }
        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
            Text(hint, fontSize = 12.sp, lineHeight = 17.sp, color = colors.quiet)
        }
    }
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
