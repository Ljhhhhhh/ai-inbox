package app.shiye.mobile.sunset

import android.media.MediaPlayer
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import android.provider.Settings
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.shiye.mobile.formatVoiceDuration
import app.shiye.mobile.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File

/** 录音回听状态：严格区分加载、播放、暂停、播完与不可用。 */
internal enum class PlaybackStatus {
    Idle, Loading, Playing, Paused, Finished, Unavailable
}

internal data class PlaybackState(
    val audioId: String = "",
    val status: PlaybackStatus = PlaybackStatus.Idle,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val error: String = "",
) {
    /** 真实播放进度（0f..1f）；未知总时长时不伪造进度。 */
    val progress: Float
        get() = when {
            status == PlaybackStatus.Finished && durationMs > 0L -> 1f
            durationMs <= 0L -> 0f
            else -> (positionMs.toFloat() / durationMs.toFloat()).coerceIn(0f, 1f)
        }
}

/** 底层音频播放引擎抽象，默认用 [MediaPlayerEngine]，测试可注入假实现。 */
internal interface PlaybackEngine {
    val isPlaying: Boolean
    val currentPositionMs: Long
    val durationMs: Long
    fun prepare(file: File, onCompleted: () -> Unit, onError: (String) -> Unit): Long
    fun start()
    fun pause()
    fun release()
}

internal class MediaPlayerEngine : PlaybackEngine {
    private var player: MediaPlayer? = null

    override val isPlaying: Boolean
        get() = runCatching { player?.isPlaying == true }.getOrDefault(false)

    override val currentPositionMs: Long
        get() = runCatching { player?.currentPosition?.toLong()?.coerceAtLeast(0L) ?: 0L }.getOrDefault(0L)

    override val durationMs: Long
        get() = runCatching { player?.duration?.toLong()?.coerceAtLeast(0L) ?: 0L }.getOrDefault(0L)

    override fun prepare(file: File, onCompleted: () -> Unit, onError: (String) -> Unit): Long {
        release()
        require(file.isFile && file.length() > 0L) { "录音文件不可用。" }
        val device = MediaPlayer()
        try {
            device.setDataSource(file.absolutePath)
            device.setOnCompletionListener { onCompleted() }
            device.setOnErrorListener { _, _, _ ->
                onError("录音暂时放不出来，请再试一次。")
                true
            }
            device.prepare()
            player = device
            return device.duration.toLong().coerceAtLeast(0L)
        } catch (ex: Exception) {
            runCatching { device.release() }
            throw ex
        }
    }

    override fun start() {
        player?.start()
    }

    override fun pause() {
        runCatching { if (player?.isPlaying == true) player?.pause() }
    }

    override fun release() {
        val current = player
        player = null
        runCatching { current?.release() }
    }
}

/** 进程内保证同一时间只有一段录音在播放。 */
internal object ActivePlaybackGuard {
    private var owner: RecordingPlayer? = null

    @Synchronized
    fun claim(player: RecordingPlayer) {
        val previous = owner
        owner = player
        if (previous != null && previous !== player) previous.stop()
    }

    @Synchronized
    fun release(player: RecordingPlayer) {
        if (owner === player) owner = null
    }

    @Synchronized
    fun stopAll() {
        val previous = owner
        owner = null
        previous?.stop()
    }
}

/**
 * 统一录音回听控制器。
 * 支持真实进度与时长、暂停/继续/停止、播完与不可用状态；同一时刻只放一段；
 * 录音开始或页面离开时立刻停止并释放 [MediaPlayer]。
 */
@Stable
internal class RecordingPlayer(
    private val scope: CoroutineScope,
    private val engineFactory: () -> PlaybackEngine = ::MediaPlayerEngine,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val pollIntervalMs: Long = 80L,
) {
    var state by mutableStateOf(PlaybackState())
        private set

    private var engine: PlaybackEngine? = null
    private var loadJob: Job? = null
    private var pollJob: Job? = null
    private var sessionToken: Long = 0L

    /** 面向单个 [audioId] 的视图状态；若当前在放别的录音，此条显示为静止态。 */
    fun stateFor(audioId: String, fallbackDurationMs: Long = 0L): PlaybackState {
        val fallback = fallbackDurationMs.coerceAtLeast(0L)
        if (audioId.isBlank()) {
            return PlaybackState(status = PlaybackStatus.Unavailable, error = "没有可播放的录音。")
        }
        val current = state
        return if (current.audioId == audioId) {
            if (current.durationMs <= 0L && fallback > 0L) current.copy(durationMs = fallback) else current
        } else {
            PlaybackState(audioId = audioId, status = PlaybackStatus.Idle, durationMs = fallback)
        }
    }

    /** 点播放键：播放中暂停、暂停中继续、其余开始加载并播放。 */
    fun toggle(
        audioId: String,
        fallbackDurationMs: Long = 0L,
        resolveFile: suspend () -> File,
    ) {
        if (audioId.isBlank()) {
            state = PlaybackState(status = PlaybackStatus.Unavailable, error = "没有可播放的录音。")
            return
        }
        val current = state
        if (current.audioId == audioId) {
            when (current.status) {
                PlaybackStatus.Playing -> {
                    pause()
                    return
                }
                PlaybackStatus.Paused -> {
                    resume()
                    return
                }
                PlaybackStatus.Loading -> return
                else -> Unit
            }
        }
        play(audioId, fallbackDurationMs, resolveFile)
    }

    fun play(
        audioId: String,
        fallbackDurationMs: Long = 0L,
        resolveFile: suspend () -> File,
    ) {
        if (audioId.isBlank()) {
            state = PlaybackState(status = PlaybackStatus.Unavailable, error = "没有可播放的录音。")
            return
        }
        ActivePlaybackGuard.claim(this)
        stopEngineOnly()
        val token = ++sessionToken
        val fallback = fallbackDurationMs.coerceAtLeast(0L)
        state = PlaybackState(
            audioId = audioId,
            status = PlaybackStatus.Loading,
            positionMs = 0L,
            durationMs = fallback,
        )
        loadJob = scope.launch {
            val nextEngine = engineFactory()
            try {
                val preparedDuration = withContext(ioDispatcher) {
                    val file = resolveFile()
                    nextEngine.prepare(
                        file = file,
                        onCompleted = { scope.launch { handleCompleted(token, audioId) } },
                        onError = { message -> scope.launch { handleError(token, audioId, message) } },
                    )
                }
                if (token != sessionToken || !isActive) {
                    nextEngine.release()
                    return@launch
                }
                engine = nextEngine
                val duration = if (preparedDuration > 0L) preparedDuration else fallback
                nextEngine.start()
                state = PlaybackState(
                    audioId = audioId,
                    status = PlaybackStatus.Playing,
                    positionMs = 0L,
                    durationMs = duration,
                )
                startPolling(token, audioId)
            } catch (cancelled: CancellationException) {
                nextEngine.release()
                throw cancelled
            } catch (failure: Exception) {
                nextEngine.release()
                if (token == sessionToken) {
                    ActivePlaybackGuard.release(this@RecordingPlayer)
                    val message = failure.message?.takeIf(String::isNotBlank) ?: "录音暂时放不出来，请再试一次。"
                    state = PlaybackState(
                        audioId = audioId,
                        status = PlaybackStatus.Unavailable,
                        positionMs = 0L,
                        durationMs = fallback,
                        error = message,
                    )
                }
            }
        }
    }

    fun pause() {
        val current = state
        if (current.status != PlaybackStatus.Playing) return
        val active = engine ?: return
        pollJob?.cancel()
        pollJob = null
        active.pause()
        val pos = active.currentPositionMs.coerceIn(0L, maxOf(current.durationMs, active.currentPositionMs))
        state = current.copy(status = PlaybackStatus.Paused, positionMs = pos)
    }

    fun resume() {
        val current = state
        if (current.status != PlaybackStatus.Paused) return
        val active = engine ?: return
        ActivePlaybackGuard.claim(this)
        active.start()
        val token = sessionToken
        state = current.copy(status = PlaybackStatus.Playing)
        startPolling(token, current.audioId)
    }

    /** 停止当前播放并释放资源，保留总时长便于再次播放。 */
    fun stop() {
        val current = state
        sessionToken++
        stopEngineOnly()
        ActivePlaybackGuard.release(this)
        if (current.audioId.isNotBlank() && current.status != PlaybackStatus.Idle) {
            state = PlaybackState(
                audioId = current.audioId,
                status = PlaybackStatus.Idle,
                positionMs = 0L,
                durationMs = current.durationMs,
            )
        }
    }

    /** 当开始新的录音时调用，立刻停掉回听。 */
    fun onRecordingStateChanged(recording: Boolean) {
        if (recording) stop()
    }

    fun release() {
        sessionToken++
        stopEngineOnly()
        ActivePlaybackGuard.release(this)
        state = PlaybackState()
    }

    private fun startPolling(token: Long, audioId: String) {
        pollJob?.cancel()
        pollJob = scope.launch {
            while (isActive && token == sessionToken) {
                val active = engine ?: break
                val current = state
                if (current.audioId != audioId || current.status != PlaybackStatus.Playing) break
                val dur = active.durationMs.takeIf { it > 0L } ?: current.durationMs
                val pos = active.currentPositionMs.let { if (dur > 0L) it.coerceIn(0L, dur) else it.coerceAtLeast(0L) }
                if (pos != current.positionMs || dur != current.durationMs) {
                    state = current.copy(positionMs = pos, durationMs = dur)
                }
                delay(pollIntervalMs)
            }
        }
    }

    private fun handleCompleted(token: Long, audioId: String) {
        if (token != sessionToken) return
        pollJob?.cancel()
        pollJob = null
        val duration = engine?.durationMs?.takeIf { it > 0L } ?: state.durationMs
        engine?.release()
        engine = null
        ActivePlaybackGuard.release(this)
        state = PlaybackState(
            audioId = audioId,
            status = PlaybackStatus.Finished,
            positionMs = duration,
            durationMs = duration,
        )
    }

    private fun handleError(token: Long, audioId: String, message: String) {
        if (token != sessionToken) return
        val fallback = state.durationMs
        stopEngineOnly()
        ActivePlaybackGuard.release(this)
        state = PlaybackState(
            audioId = audioId,
            status = PlaybackStatus.Unavailable,
            positionMs = 0L,
            durationMs = fallback,
            error = message,
        )
    }

    private fun stopEngineOnly() {
        loadJob?.cancel()
        loadJob = null
        pollJob?.cancel()
        pollJob = null
        engine?.release()
        engine = null
    }
}

/** 绑定当前页面生命周期与录音状态的播放器；离页或开始录音自动停播并释放。 */
@Composable
internal fun rememberRecordingPlayer(
    recording: Boolean,
): RecordingPlayer {
    val scope = rememberCoroutineScope()
    val player = remember(scope) { RecordingPlayer(scope) }
    LaunchedEffect(recording, player) {
        player.onRecordingStateChanged(recording)
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, player) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) player.stop()
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            player.release()
        }
    }
    return player
}

/** 为 [AppState] 解析音频文件：优先读本机文件，缺失且已配对联网时从服务器下载。 */
internal suspend fun resolveRecordingFile(app: AppState, audioId: String): File = withContext(Dispatchers.IO) {
    val local = app.store.attachmentFile(audioId)
    if (local.isFile && local.length() > 0L) return@withContext local
    if (!app.data.paired) error("这段录音不在手机上，暂时无法播放。")
    if (!app.online) error("这段录音不在手机上，连上网再听。")
    app.network.downloadAudio(audioId)
}

internal fun playbackActionLabel(status: PlaybackStatus): String = when (status) {
    PlaybackStatus.Playing -> "暂停播放录音"
    PlaybackStatus.Paused -> "继续播放录音"
    PlaybackStatus.Loading -> "正在读取录音"
    PlaybackStatus.Finished -> "重新播放录音"
    PlaybackStatus.Unavailable -> "重试播放录音"
    PlaybackStatus.Idle -> "播放录音"
}

internal fun playbackStateDescription(snapshot: PlaybackState): String {
    val hasDuration = snapshot.durationMs > 0L
    val pos = formatVoiceDuration(snapshot.positionMs)
    val dur = formatVoiceDuration(snapshot.durationMs)
    return when (snapshot.status) {
        PlaybackStatus.Loading -> "正在读取录音"
        PlaybackStatus.Playing -> if (hasDuration) "正在播放，$pos，共 $dur" else "正在播放，$pos"
        PlaybackStatus.Paused -> if (hasDuration) "已暂停，$pos，共 $dur" else "已暂停，$pos"
        PlaybackStatus.Finished -> if (hasDuration) "已播完，共 $dur" else "已播完"
        PlaybackStatus.Unavailable -> snapshot.error.ifBlank { "录音不可用" }
        PlaybackStatus.Idle -> if (hasDuration) "未播放，时长 $dur" else "未播放"
    }
}

internal fun fullPlaybackTimeText(snapshot: PlaybackState): String {
    val hasDuration = snapshot.durationMs > 0L
    val pos = formatVoiceDuration(snapshot.positionMs)
    val dur = formatVoiceDuration(snapshot.durationMs)
    return when (snapshot.status) {
        PlaybackStatus.Loading -> "正在读取…"
        PlaybackStatus.Playing -> if (hasDuration) "$pos / $dur" else pos
        PlaybackStatus.Paused -> if (hasDuration) "已暂停，$pos / $dur" else "已暂停，$pos"
        PlaybackStatus.Finished -> if (hasDuration) "已播完，$dur" else "已播完"
        PlaybackStatus.Unavailable -> snapshot.error.ifBlank { "录音放不出来" }
        PlaybackStatus.Idle -> if (hasDuration) dur else "听原话"
    }
}

internal fun compactPlaybackText(snapshot: PlaybackState, caption: String): String {
    val hasDuration = snapshot.durationMs > 0L
    val pos = formatVoiceDuration(snapshot.positionMs)
    val dur = formatVoiceDuration(snapshot.durationMs)
    return when (snapshot.status) {
        PlaybackStatus.Loading -> "正在读取录音…"
        PlaybackStatus.Playing -> if (hasDuration) "$pos / $dur" else "正在播放 $pos"
        PlaybackStatus.Paused -> if (hasDuration) "已暂停，$pos / $dur" else "已暂停"
        PlaybackStatus.Finished -> if (hasDuration) "已播完，$dur" else "已播完"
        PlaybackStatus.Unavailable -> snapshot.error.ifBlank { "录音放不出来" }
        PlaybackStatus.Idle -> listOf(caption.trim(), if (hasDuration) dur else "")
            .filter(String::isNotBlank)
            .joinToString("，")
            .ifBlank { "原话" }
    }
}

/**
 * 完整回听控件（参照画板 43J）：44 dp 深色圆形按钮（触控区 ≥ 48 dp）+ 诚实水平进度线。
 * 不画假波形；未知时长时保持平线，不伪造进度。
 */
@Composable
internal fun FullVoicePlayer(
    state: PlaybackState,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
    onStop: (() -> Unit)? = null,
) {
    val c = tones
    val actionLabel = playbackActionLabel(state.status)
    val stateDesc = playbackStateDescription(state)
    val showDot = state.durationMs > 0L && state.status != PlaybackStatus.Unavailable
    val progress = if (showDot) state.progress else 0f

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        HonestProgressLine(
            progress = progress,
            showThumb = showDot,
            trackColor = c.mid.copy(alpha = 0.35f),
            activeColor = if (c.dark) c.good else c.act,
            thumbColor = c.sun,
            description = stateDesc,
            modifier = Modifier.fillMaxWidth().height(18.dp),
        )
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PlaybackCircleButton(
                diameter = 44.dp,
                iconSize = 24.dp,
                fill = c.act,
                tint = c.onAct,
                status = state.status,
                actionLabel = actionLabel,
                stateDesc = stateDesc,
                onClick = onToggle,
                modifier = Modifier.offset(x = (-2).dp),
            )
            Spacer(Modifier.width(10.dp))
            Text(
                text = fullPlaybackTimeText(state),
                modifier = Modifier.weight(1f),
                style = sayStyle(16f, if (state.status == PlaybackStatus.Unavailable) c.rust else c.quiet, line = 24f / 16f)
                    .copy(fontFeatureSettings = "tnum"),
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (onStop != null && (state.status == PlaybackStatus.Playing || state.status == PlaybackStatus.Paused)) {
                Quiet("停止", size = 14f, act = onStop)
            }
        }
    }
}

/** 面向记录和 [AppState] 的完整回听便捷入口。 */
@Composable
internal fun FullVoicePlayer(
    app: AppState,
    record: JSONObject,
    player: RecordingPlayer,
    modifier: Modifier = Modifier,
) {
    val audioId = record.str("audio_id")
    val snapshot = player.stateFor(audioId, record.optLong("voice_duration"))
    FullVoicePlayer(
        state = snapshot,
        onToggle = {
            player.toggle(audioId, record.optLong("voice_duration")) { resolveRecordingFile(app, audioId) }
        },
        onStop = { player.stop() },
        modifier = modifier,
    )
}

/**
 * 小型回听控件（参照画板 43E）：36 dp 浅色圆形按钮（触控区 ≥ 48 dp）+ 日期/时长说明。
 * 播放或暂停且已知时长时，在文字下方展示细条诚实进度。
 */
@Composable
internal fun CompactVoicePlayer(
    state: PlaybackState,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
    caption: String = "",
    onDark: Boolean = false,
) {
    val c = tones
    val ins = inside
    val fill = if (onDark) ins.field else c.soft
    val tint = if (onDark) ins.ink else c.act
    val textColor = when {
        state.status == PlaybackStatus.Unavailable -> if (onDark) ins.accent else c.rust
        onDark -> ins.dim
        else -> c.quiet
    }
    val actionLabel = playbackActionLabel(state.status)
    val stateDesc = playbackStateDescription(state)
    val showMiniProgress = state.durationMs > 0L &&
        (state.status == PlaybackStatus.Playing || state.status == PlaybackStatus.Paused)

    Row(
        modifier = modifier,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PlaybackCircleButton(
            diameter = 36.dp,
            iconSize = 22.dp,
            fill = fill,
            tint = tint,
            status = state.status,
            actionLabel = actionLabel,
            stateDesc = stateDesc,
            onClick = onToggle,
            modifier = Modifier.offset(x = (-6).dp),
        )
        Column(
            modifier = Modifier.weight(1f, fill = false),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = compactPlaybackText(state, caption),
                style = sayStyle(14f, textColor, line = 22f / 14f).copy(fontFeatureSettings = "tnum"),
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (showMiniProgress) {
                HonestProgressLine(
                    progress = state.progress,
                    showThumb = false,
                    trackColor = if (onDark) ins.dim.copy(alpha = 0.28f) else c.mid.copy(alpha = 0.32f),
                    activeColor = if (onDark) ins.accent else c.act,
                    thumbColor = c.sun,
                    description = stateDesc,
                    modifier = Modifier.widthIn(min = 96.dp, max = 180.dp).fillMaxWidth().height(4.dp),
                )
            }
        }
    }
}

/** 面向记录和 [AppState] 的小型回听便捷入口。 */
@Composable
internal fun CompactVoicePlayer(
    app: AppState,
    record: JSONObject,
    player: RecordingPlayer,
    modifier: Modifier = Modifier,
    caption: String = "",
    onDark: Boolean = false,
) {
    val audioId = record.str("audio_id")
    val snapshot = player.stateFor(audioId, record.optLong("voice_duration"))
    CompactVoicePlayer(
        state = snapshot,
        onToggle = {
            player.toggle(audioId, record.optLong("voice_duration")) { resolveRecordingFile(app, audioId) }
        },
        modifier = modifier,
        caption = caption,
        onDark = onDark,
    )
}

@Composable
private fun PlaybackCircleButton(
    diameter: Dp,
    iconSize: Dp,
    fill: Color,
    tint: Color,
    status: PlaybackStatus,
    actionLabel: String,
    stateDesc: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val animationsOff = remember(context, status) {
        runCatching {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        }.getOrDefault(false)
    }
    Box(
        modifier = modifier
            .size(48.dp)
            .clip(CircleShape)
            .clickable(
                enabled = status != PlaybackStatus.Loading,
                role = Role.Button,
                onClickLabel = actionLabel,
                onClick = onClick,
            )
            .semantics(mergeDescendants = true) {
                contentDescription = actionLabel
                stateDescription = stateDesc
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.size(diameter).clip(CircleShape).background(fill),
            contentAlignment = Alignment.Center,
        ) {
            when (status) {
                PlaybackStatus.Loading -> if (animationsOff) {
                    CircularProgressIndicator(
                        progress = { 0.72f },
                        modifier = Modifier.size(iconSize - 4.dp),
                        strokeWidth = 2.dp,
                        color = tint,
                        trackColor = tint.copy(alpha = 0.22f),
                    )
                } else {
                    CircularProgressIndicator(
                        modifier = Modifier.size(iconSize - 4.dp),
                        strokeWidth = 2.dp,
                        color = tint,
                    )
                }
                PlaybackStatus.Playing -> PauseGlyph(tint = tint, modifier = Modifier.size(iconSize))
                else -> PlayGlyph(tint = tint, modifier = Modifier.size(iconSize))
            }
        }
    }
}

@Composable
private fun HonestProgressLine(
    progress: Float,
    showThumb: Boolean,
    trackColor: Color,
    activeColor: Color,
    thumbColor: Color,
    description: String,
    modifier: Modifier = Modifier,
) {
    val clamped = progress.coerceIn(0f, 1f)
    Canvas(
        modifier = modifier.semantics {
            contentDescription = "播放进度"
            stateDescription = description
            if (showThumb) progressBarRangeInfo = ProgressBarRangeInfo(clamped, 0f..1f)
        },
    ) {
        val centerY = size.height / 2f
        val thumbRadius = if (showThumb) 6.dp.toPx() else 0f
        val stroke = if (showThumb) 2.5.dp.toPx() else 2.dp.toPx()
        val startX = thumbRadius
        val endX = (size.width - thumbRadius).coerceAtLeast(startX)
        val span = (endX - startX).coerceAtLeast(0f)
        val activeX = startX + span * clamped

        drawLine(
            color = trackColor,
            start = Offset(startX, centerY),
            end = Offset(endX, centerY),
            strokeWidth = stroke,
            cap = StrokeCap.Round,
        )
        if (clamped > 0f && span > 0f) {
            drawLine(
                color = activeColor,
                start = Offset(startX, centerY),
                end = Offset(activeX, centerY),
                strokeWidth = stroke,
                cap = StrokeCap.Round,
            )
        }
        if (showThumb) {
            drawCircle(
                color = thumbColor,
                radius = thumbRadius,
                center = Offset(activeX, centerY),
            )
        }
    }
}

@Composable
private fun PlayGlyph(tint: Color, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val path = Path().apply {
            moveTo(w * 0.34f, h * 0.22f)
            lineTo(w * 0.78f, h * 0.50f)
            lineTo(w * 0.34f, h * 0.78f)
            close()
        }
        drawPath(path, color = tint)
    }
}

@Composable
private fun PauseGlyph(tint: Color, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val barWidth = w * 0.16f
        val barHeight = h * 0.54f
        val top = (h - barHeight) / 2f
        val radius = CornerRadius(barWidth / 2f, barWidth / 2f)
        drawRoundRect(
            color = tint,
            topLeft = Offset(w * 0.28f, top),
            size = Size(barWidth, barHeight),
            cornerRadius = radius,
        )
        drawRoundRect(
            color = tint,
            topLeft = Offset(w * 0.56f, top),
            size = Size(barWidth, barHeight),
            cornerRadius = radius,
        )
    }
}
