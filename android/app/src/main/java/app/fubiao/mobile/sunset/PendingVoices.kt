package app.fubiao.mobile.sunset

import android.content.Intent
import android.provider.Settings
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.formatVoiceDuration
import app.fubiao.mobile.str
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Stable
internal class PendingVoices(private val app: AppState, val sun: VoiceKeyState) {
    var items by mutableStateOf<List<KeptRecording>>(emptyList())
        private set

    suspend fun reload(): List<KeptRecording> {
        val pending = app.pendingRecordings().filter {
            it.route.isBlank() || it.route == AppState.Home || it.route == AppState.Library
        }
        val saved = if (pending.isEmpty()) emptySet() else app.data.records.mapNotNullTo(hashSetOf()) {
            it.str("audio_id").takeIf(String::isNotBlank)
        }
        pending.filter { it.id in saved }.forEach { app.forgetRecording(it.id) }
        items = pending.filterNot { it.id in saved }
        sun.kept = items.isNotEmpty()
        return items
    }

    var justFailed by mutableStateOf("")
        private set

    suspend fun keep(id: String, duration: Long): Boolean = app.keepVoice(id, duration).also { saved ->
        if (!saved) {
            sun.failureAlpha.snapTo(if (motionOff()) 1f else 0f)
            justFailed = id
        } else if (justFailed == id) justFailed = ""
        reload()
    }

    suspend fun forget(id: String) {
        app.forgetRecording(id)
        reload()
    }
}

@Composable
internal fun rememberPendingVoices(app: AppState, sun: VoiceKeyState): PendingVoices {
    val pending = remember(app, sun) { PendingVoices(app, sun) }
    LaunchedEffect(app.data.revision, app.returned) { pending.reload() }
    return pending
}

@Composable
internal fun PendingVoiceRows(app: AppState, pending: PendingVoices,
                             retry: suspend (id: String, duration: Long) -> Boolean = pending::keep,
                             modifier: Modifier = Modifier) {
    val full by produceState(false, pending.items) {
        value = withContext(Dispatchers.IO) { app.context.filesDir.usableSpace < 20L * 1024 * 1024 }
    }
    val player = rememberRecordingPlayer(app.recorder.recording)
    var discard by remember { mutableStateOf<KeptRecording?>(null) }
    Column(modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        pending.items.forEach { voice ->
            key(voice.id) {
                TintCard(Tint.Error, Modifier.semantics { liveRegion = LiveRegionMode.Polite }) {
                    Column(Modifier.graphicsLayer {
                        alpha = if (pending.justFailed == voice.id) pending.sun.failureAlpha.value else 1f
                    }) {
                        Say(if (full) "没存成，手机空间不够了" else "有一段录音没存成", 17f, color = tones.rust, strong = true)
                        Say("录音还留在这台手机上", 14f, Modifier.padding(top = 2.dp), color = tones.sub)
                    }
                    CompactVoicePlayer(player.stateFor(voice.id, voice.durationMs), onToggle = {
                        player.toggle(voice.id, voice.durationMs) { resolveRecordingFile(app, voice.id) }
                    }, caption = "录音")
                    ActRow {
                        TideSoft("再试一次", enabled = !app.quick.busy && !pending.sun.working && !app.recorder.recording) {
                            app.scope.launch { pending.sun.settle { retry(voice.id, voice.durationMs) } }
                        }
                        if (full) TideLink("去清理空间") { runCatching {
                            app.context.startActivity(Intent(Settings.ACTION_INTERNAL_STORAGE_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        } }
                        TideLink("不要了") { discard = voice }
                    }
                }
            }
        }
    }
    discard?.let { voice ->
        TideSheet("放弃这段录音？", { discard = null }) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Say("时长", 15f, color = tones.sub)
                Num(formatVoiceDuration(voice.durationMs), 15f, color = tones.sub)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                TideSoft("继续留着", Modifier.weight(1f)) { discard = null }
                TideLink("放弃录音", Modifier.weight(1f), color = tones.rust) {
                    discard = null
                    if (player.state.audioId == voice.id) player.stop()
                    app.scope.launch { pending.forget(voice.id) }
                }
            }
        }
    }
}
