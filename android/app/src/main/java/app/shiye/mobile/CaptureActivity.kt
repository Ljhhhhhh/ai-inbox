package app.shiye.mobile

import android.Manifest
import android.content.Intent
import android.graphics.Color
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleResumeEffect
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 保存后的提示：只有连着服务器时才说「已保存到拾页」。 */
internal fun captureMessage(duplicate: Boolean, connected: Boolean) = when {
    duplicate -> "已有这条记录，已合并到原记录"
    connected -> "已保存到拾页"
    else -> "已存本机"
}

/** 从桌面小组件打开的输入层：记完就关，回到桌面。 */
class CaptureActivity : ComponentActivity() {
    private lateinit var store: Store
    private lateinit var voice: Voice
    private var draft by mutableStateOf(QuickDraft())
    private var saved = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store = Store.of(this)
        voice = Voice(this)
        draft = store.quickDraft()
        val startWithVoice = intent.action == VOICE
        val restored = draft.canSubmit
        enableEdgeToEdge()
        setContent {
            val themeMode = remember { ThemeMode.from(store.get("theme_mode")) }
            val darkTheme = when (themeMode) {
                ThemeMode.dark -> true
                ThemeMode.light -> false
                ThemeMode.system -> isSystemInDarkTheme()
            }
            LaunchedEffect(darkTheme) {
                val bars = if (darkTheme) SystemBarStyle.dark(Color.TRANSPARENT)
                    else SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                enableEdgeToEdge(statusBarStyle = bars, navigationBarStyle = bars)
            }
            ShiyeTheme(darkTheme = darkTheme) { CaptureSheet(startWithVoice, restored) }
        }
    }

    // 返回主界面时它的 onResume 早于这里的 onStop，草稿要在 onPause 落盘。
    override fun onPause() {
        if (!saved) store.saveQuickDraft(draft)
        super.onPause()
    }

    override fun onDestroy() {
        voice.close()
        super.onDestroy()
    }

    private fun done(duplicate: Boolean, needsRepair: Boolean = false) {
        saved = true
        SyncWorker.enqueue(this)
        val online = getSystemService(ConnectivityManager::class.java).activeNetwork != null
        val message = if (needsRepair) "已保留原文。内容含 U+0000，需修正同步稿。"
            else captureMessage(duplicate, online && Network(this).paired)
        Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
        finish()
    }

    @Composable
    private fun CaptureSheet(startWithVoice: Boolean, restored: Boolean) {
        val scope = rememberCoroutineScope()
        var voiceMode by remember { mutableStateOf(startWithVoice) }
        var denied by remember { mutableStateOf(false) }
        var saving by remember { mutableStateOf(false) }
        var message by remember { mutableStateOf("") }
        val controller = rememberVoiceCaptureController(voice, store) { message = it }

        fun save(write: () -> Pair<String, Boolean>, needsRepair: Boolean = false) {
            saving = true
            message = ""
            scope.launch {
                try {
                    val (_, duplicate) = withContext(Dispatchers.IO) { write() }
                    done(duplicate, needsRepair)
                } catch (ex: CancellationException) {
                    throw ex
                } catch (_: Exception) {
                    saving = false
                    message = "保存失败，请重试。"
                }
            }
        }

        fun record() {
            message = ""
            controller.start { audioId, duration ->
                save({ store.captureVoice(audioId, duration, draft.chosen ?: Kind.idea, think = false) })
            }
        }

        val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            denied = !granted
            if (granted) record()
        }
        LaunchedEffect(voiceMode) {
            if (voiceMode) {
                if (controller.hasPermission()) record() else permission.launch(Manifest.permission.RECORD_AUDIO)
            }
        }
        // 从系统设置开完权限回来，直接接着录。
        LifecycleResumeEffect(Unit) {
            if (denied && controller.hasPermission()) {
                denied = false
                record()
            }
            onPauseOrDispose {}
        }

        Box(
            Modifier.fillMaxSize().clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                // 录音时点空白处不关闭，免得误触丢掉正在说的话。
                onClick = { if (!saving && !controller.recording) finish() }
            ),
            contentAlignment = Alignment.BottomCenter
        ) {
            Surface(
                shape = RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp),
                color = ShiyePalette.paper,
                modifier = Modifier.fillMaxWidth()
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
            ) {
                Column(Modifier.navigationBarsPadding().imePadding().padding(20.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        ShiyeMark(Modifier.size(22.dp))
                        Text(
                            when {
                                !voiceMode -> "记一条"
                                denied -> "无法录音"
                                controller.recording -> "正在录音"
                                else -> "语音记录"
                            },
                            Modifier.padding(start = 8.dp).weight(1f),
                            color = ShiyePalette.ink, fontSize = 15.sp, fontWeight = FontWeight.SemiBold
                        )
                        if (controller.recording) {
                            Text(formatVoiceDuration(controller.elapsedMs), color = ShiyePalette.quiet, fontSize = 13.sp)
                        } else {
                            TextButton(onClick = { finish() }, enabled = !saving) { Text("关闭", color = ShiyePalette.quiet) }
                        }
                    }
                    when {
                        !voiceMode -> TextCapture(
                            restored, saving,
                            onVoice = { voiceMode = true },
                            onSend = {
                                val input = draft.copy(think = false)
                                val canThink = Network(this@CaptureActivity).everPaired
                                save({
                                    store.submitQuickDraft(input, canThink).also { (id, duplicate) ->
                                        if (!duplicate) Reminders.applyDraft(applicationContext, id, input)
                                    }
                                }, containsNullCharacter(input.text))
                            }
                        )
                        denied -> {
                            Text("需要麦克风权限才能录语音。", Modifier.padding(vertical = 20.dp), color = ShiyePalette.ink)
                            Choices("改用文字", { voiceMode = false; denied = false }, "去开启", {
                                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.fromParts("package", packageName, null)))
                            })
                        }
                        else -> {
                            val view = LocalView.current
                            DisposableEffect(controller.recording) {
                                view.keepScreenOn = controller.recording
                                onDispose { view.keepScreenOn = false }
                            }
                            Wave(controller.levels)
                            if (controller.recording) {
                                Choices("取消", { controller.finishOrCancel(cancel = true); finish() },
                                    "完成并保存", { controller.finishOrCancel(cancel = false) })
                            } else {
                                Choices("改用文字", { voiceMode = false; message = "" }, "重新录音", { record() }, !saving)
                            }
                        }
                    }
                    if (message.isNotEmpty()) {
                        Text(message, Modifier.padding(top = 10.dp), color = ShiyePalette.rust, fontSize = 13.sp)
                    }
                }
            }
        }
    }

    @Composable
    private fun TextCapture(restored: Boolean, saving: Boolean, onVoice: () -> Unit, onSend: () -> Unit) {
        val focus = remember { FocusRequester() }
        var field by remember { mutableStateOf(TextFieldValue(draft.text, TextRange(draft.text.length))) }
        LaunchedEffect(Unit) { focus.requestFocus() }
        BasicTextField(
            value = field,
            onValueChange = {
                field = it
                draft = draft.copy(text = it.text)
            },
            enabled = !saving,
            maxLines = 6,
            textStyle = MaterialTheme.typography.bodyLarge.copy(color = ShiyePalette.ink, fontSize = 17.sp),
            cursorBrush = SolidColor(ShiyePalette.orange),
            modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp).heightIn(min = 48.dp).focusRequester(focus),
            decorationBox = { inner ->
                if (field.text.isEmpty()) Text("记下想法…", color = ShiyePalette.quiet, fontSize = 17.sp)
                inner()
            }
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                val note = listOfNotNull(
                    "已接着上次的草稿".takeIf { restored },
                    "含 ${draft.attachments.size} 个附件".takeIf { draft.attachments.isNotEmpty() }
                ).joinToString(" · ")
                if (note.isNotEmpty()) {
                    Box(Modifier.size(7.dp).background(ShiyePalette.green, CircleShape))
                    Text(note, Modifier.padding(start = 7.dp), color = ShiyePalette.quiet, fontSize = 12.sp)
                }
            }
            FilledIconButton(
                onClick = onVoice, enabled = !saving,
                colors = IconButtonDefaults.filledIconButtonColors(
                    containerColor = ShiyePalette.composerChip, contentColor = ShiyePalette.pine)
            ) { Icon(painterResource(R.drawable.shiye_voice), "语音记录", Modifier.size(22.dp)) }
            Spacer(Modifier.width(10.dp))
            FilledIconButton(onClick = onSend, enabled = !saving && draft.canSubmit) {
                Icon(painterResource(R.drawable.shiye_up), "发送", Modifier.size(22.dp))
            }
        }
    }

    @Composable
    private fun Wave(levels: List<Float>) {
        Row(
            Modifier.fillMaxWidth().height(96.dp),
            horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically
        ) {
            levels.forEach {
                Box(Modifier.width(4.dp).height((56 * it).dp).clip(CircleShape).background(ShiyePalette.pine))
            }
        }
    }

    @Composable
    private fun Choices(
        quiet: String, onQuiet: () -> Unit, main: String, onMain: () -> Unit, enabled: Boolean = true
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            FilledTonalButton(onQuiet, Modifier.heightIn(min = 48.dp), enabled,
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor = ShiyePalette.composerChip, contentColor = ShiyePalette.ink)
            ) { Text(quiet) }
            Button(onMain, Modifier.heightIn(min = 48.dp), enabled) { Text(main) }
        }
    }

    companion object {
        const val TEXT = "app.shiye.mobile.CAPTURE_TEXT"
        const val VOICE = "app.shiye.mobile.CAPTURE_VOICE"
    }
}
