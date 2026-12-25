package app.shiye.mobile.sunset

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import app.shiye.mobile.*
import app.shiye.mobile.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** 回话条右侧按钮的状态（纯逻辑，供单测验证）。 */
internal enum class ReplyAction { Working, Stop, Wait, Send, Speak, None }

/**
 * [working] 是本机正在存或正在发，[replying] 是上一句还没回完，[canStop] 是服务器正在答、现在叫得停。
 * 叫不停的时候（还没发出去、已请求停止、没连上）只能等，写好的字留着。
 */
internal fun replyAction(hasContent: Boolean, canTranscribe: Boolean, working: Boolean, replying: Boolean, canStop: Boolean): ReplyAction = when {
    working -> ReplyAction.Working
    replying -> if (canStop) ReplyAction.Stop else ReplyAction.Wait
    hasContent -> ReplyAction.Send
    canTranscribe -> ReplyAction.Speak
    else -> ReplyAction.None
}

internal fun replyHint(kind: Kind, inTalk: Boolean, hasPendingQuestion: Boolean): String = when {
    inTalk && hasPendingQuestion -> "回答这个问题"
    inTalk -> "写一句"
    kind == Kind.idea || kind == Kind.note -> "接着想"
    else -> "问问这一页"
}

/** 等回话时说清还能写；空着又能录音时，把按住说话也写出来。 */
internal fun replyBarHint(hint: String, replying: Boolean, canHold: Boolean): String = when {
    replying -> "可以先写下一句"
    canHold -> "$hint，或按住说话"
    else -> hint
}

/** 供聊一聊把撤回的草稿填回回话条并聚焦。 */
@Stable
internal class ReplyBarController {
    var pendingRecover by mutableStateOf<TalkDraft?>(null)
    fun recover(draft: TalkDraft) { pendingRecover = draft }
}

/**
 * 详情页（文章、内容判断、想法、笔记、待办）与聊一聊/结论页共用的页面外框：
 * 没有山，底部常驻一行回话条，和首屏输入条是同一张卡片。
 * 收起时左边是「更多」，卡片一行；写字时「更多」收走，文字独占整行，照片和文件排在下面。
 * 右侧按钮一直在同一个位置，跟着 [ReplyAction] 变。
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun DetailReplyPage(
    app: AppState,
    record: JSONObject,
    hint: String,
    inTalk: Boolean = false,
    talkBusyOverride: Boolean? = null,
    hasConclusion: Boolean = false,
    talkMessageCount: Int = 0,
    showHistory: Boolean = false,
    memoryRoute: String = "memory:${record.str("id")}",
    onToggleHistory: () -> Unit = {},
    onMakeConclusion: () -> Unit = {},
    onExitSkill: () -> Unit = {},
    onCancelTask: (() -> Unit)? = null,
    controller: ReplyBarController? = null,
    onVoiceSent: (() -> Unit)? = null,
    content: @Composable BoxScope.() -> Unit,
) {
    val c = tones
    val id = record.str("id")
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val focusRequester = remember { FocusRequester() }
    val draftEntry = remember(app, id) { app.talkDrafts.entry(id) }
    val draft = draftEntry.draft
    val sending = draftEntry.sending
    var field by remember(id) { mutableStateOf(TextFieldValue(draft.text, TextRange(draft.text.length))) }
    var focused by remember(id) { mutableStateOf(false) }
    var pageEdited by remember(id) { mutableStateOf(false) }
    var importing by remember(id) { mutableStateOf(false) }
    var localError by remember(id) { mutableStateOf("") }
    var moreOpen by rememberSaveable(id) { mutableStateOf(false) }
    var deleting by rememberSaveable(id) { mutableStateOf(false) }
    var savingVoice by remember(id) { mutableStateOf(false) }
    // 点一下开始的录音，没有按着的手指。
    var tapped by remember(id) { mutableStateOf(false) }
    // 按着输入区说话时，不让文字框自己的长按抢焦点、弹键盘。
    var heldField by remember(id) { mutableStateOf(false) }
    LaunchedEffect(app.recorder.recording) { if (!app.recorder.recording) heldField = false }

    var loadedBusy by remember(id) { mutableStateOf(false) }
    // 服务器正在答的那一句。还有待传操作时叫不停，留空。
    var answering by remember(id) { mutableStateOf("") }
    var hasConversation by remember(id) { mutableStateOf(inTalk) }
    LaunchedEffect(id, app.data.revision, inTalk) {
        val pending = app.data.pendingOf(id)
        val messages = withContext(Dispatchers.IO) { app.store.conversationMessages(id).filterNot { it.withdrawnTalk() } }
        hasConversation = messages.isNotEmpty()
        loadedBusy = talkBusy(messages, pending)
        answering = if (pending.any { it.kind in talkOps }) "" else orderTalk(messages)
            .lastOrNull { it.str("role") == "assistant" && it.str("status") in setOf("queued", "running") }?.str("id").orEmpty()
    }
    // 同记录在另一页编辑、发送清空或撤回恢复时，同步到当前输入框。
    LaunchedEffect(id, draftEntry.version) {
        if (draftEntry.draft.text != field.text) {
            field = TextFieldValue(draftEntry.draft.text, TextRange(draftEntry.draft.text.length))
        }
    }
    LaunchedEffect(controller?.pendingRecover) {
        val recovered = controller?.pendingRecover ?: return@LaunchedEffect
        controller.pendingRecover = null
        app.talkDrafts.syncFromStore(id, recovered)
        field = TextFieldValue(recovered.text, TextRange(recovered.text.length))
        localError = ""
        focusRequester.requestFocus()
    }
    DisposableEffect(app, id) {
        onDispose { app.talkDrafts.flushIfDirty(id, pageEdited) }
    }

    val effectiveBusy = talkBusyOverride ?: loadedBusy
    fun editDraft(next: TalkDraft, immediately: Boolean = false) {
        if (sending) return
        pageEdited = true
        localError = ""
        app.talkDrafts.edit(id, next, immediately)
    }

    val pickAttach = rememberTalkAttach(
        app = app,
        files = draft.files,
        onImporting = { importing = it },
        onError = { localError = it },
        save = { files -> editDraft(draft.revised(files = files), immediately = true) },
    )

    val startRoute = remember(id) { app.route }

    fun sendDraft() {
        if (sending || importing || savingVoice) return
        if (effectiveBusy) {
            app.warn("上一句还没回完，等回完再发")
            return
        }
        val current = draft
        if (current.text.isBlank() && current.files.isEmpty()) return
        pageEdited = false
        localError = ""
        val fromRoute = app.route
        app.scope.launch {
            app.talkDrafts.send(id) { latest -> app.sendTalkDraft(id, latest, clear = true) }
                .onSuccess {
                    focusManager.clearFocus()
                    if (!inTalk && app.route == fromRoute) app.go("talk:$id")
                }
        }
    }

    fun sendVoice(audio: String, duration: Long, retry: Boolean = false) {
        if (savingVoice) return
        savingVoice = true
        app.scope.launch {
            try {
                // 说完时已经不在这一页，就不替用户发，录音留着等重试。
                if ((retry || app.route == startRoute) && app.send(id, audioId = audio, durationMs = duration)) {
                    onVoiceSent?.invoke()
                    if (retry) app.say("已存本机，等待发送", "去看") { app.go("talk:$id") }
                    if (!inTalk && app.route == startRoute) app.go("talk:$id")
                } else {
                    app.receipt = Receipt("没发出去，录音已保留", "重试", good = false) { sendVoice(audio, duration, retry = true) }
                }
            } finally {
                savingVoice = false
            }
        }
    }

    fun stopReply() {
        val reply = answering
        if (reply.isBlank()) return
        app.scope.launch {
            app.talkReplyAction(id, reply, cancel = true).onFailure { app.warn("没能停止，请再试一次。") }
        }
    }

    val hasContent = draft.text.isNotBlank() || draft.files.isNotEmpty()
    val action = replyAction(
        hasContent = hasContent,
        canTranscribe = app.data.canTranscribe,
        working = sending || importing || savingVoice,
        replying = effectiveBusy,
        canStop = answering.isNotBlank() && app.data.paired,
    )
    val imeVisible = rememberImeVisible()
    val canHold = canHoldToRecord(
        voiceAvailable = action == ReplyAction.Speak,
        busy = false,
        textEmpty = field.text.isEmpty(),
        imeVisible = imeVisible || focused,
    )
    fun speak() {
        focusManager.clearFocus()
        tapped = true
        if (!app.recorder.start { audio, duration -> sendVoice(audio, duration) }) tapped = false
    }
    val microphone = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) speak() else app.recorder.show("没有麦克风权限，可以先写一句，或去系统设置打开")
    }
    BlurWithKeyboard()

    val topSafe = WindowInsets.statusBars.union(WindowInsets.displayCutout)
        .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
    val bottomSafe = WindowInsets.ime.union(WindowInsets.navigationBars).only(WindowInsetsSides.Bottom)

    Box(Modifier.fillMaxSize().background(c.skyTop)) {
        Column(Modifier.fillMaxSize().windowInsetsPadding(topSafe)) {
            BoxWithConstraints(
                Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .clipToBounds()
                    .topVeil(c.skyTop)
            ) {
                CompositionLocalProvider(LocalHillViewport provides HillViewport(maxHeight, 0.dp, room = 16.dp)) {
                    Box(Modifier.fillMaxSize(), content = content)
                }
            }

            // 回执与错误提示，位于回话条上方。
            val errorText = localError.ifBlank { draftEntry.error }
            if (importing) {
                Say("正在存附件。", 14f, Modifier.padding(horizontal = Margin, vertical = 4.dp), color = c.quiet)
            } else if (errorText.isNotBlank()) {
                Say(
                    errorText,
                    14f,
                    Modifier
                        .padding(horizontal = Margin, vertical = 4.dp)
                        .semantics { liveRegion = LiveRegionMode.Polite },
                    color = c.rust,
                )
            }
            app.receipt?.let { receipt ->
                Box(
                    Modifier
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(20.dp))
                        .background(c.near)
                ) {
                    ReceiptLine(receipt, c.onNear) { app.receipt = null; receipt.act?.invoke() }
                }
            }

            Row(
                Modifier
                    .fillMaxWidth()
                    .windowInsetsPadding(bottomSafe)
                    .padding(start = 12.dp, end = 12.dp, top = 6.dp, bottom = 8.dp),
                verticalAlignment = Alignment.Bottom,
            ) {
                AnimatedVisibility(!focused, enter = SideIn, exit = SideOut) {
                    Box(
                        Modifier
                            .padding(end = 8.dp, bottom = 4.dp)
                            .size(48.dp)
                            .shadow(if (c.dark) 6.dp else 8.dp, CircleShape)
                            .background(c.writeCardBg)
                            .border(1.dp, c.writeCardStroke, CircleShape)
                            .clickable(role = Role.Button) {
                                focusManager.clearFocus()
                                moreOpen = true
                            }
                            .semantics { contentDescription = "更多" },
                        contentAlignment = Alignment.Center,
                    ) { Icon(painterResource(R.drawable.sunset_more), null, Modifier.size(22.dp), tint = c.ink) }
                }

                ComposerCard(open = focused, modifier = Modifier.weight(1f), error = errorText.isNotBlank() && !importing) {
                    // 右下角的按钮不随展开换位置，按住说话时手指下面一直是它。
                    Box(contentAlignment = Alignment.BottomEnd) {
                        Column(Modifier.fillMaxWidth()) {
                            Box(
                                Modifier.fillMaxWidth().holdToRecord(
                                    enabled = canHold,
                                    controller = app.recorder,
                                    holdDelayMs = INPUT_HOLD_DELAY_MS,
                                    onShortTap = {
                                        focusRequester.requestFocus()
                                        keyboard?.show()
                                    },
                                    onBeforeStart = {
                                        tapped = false
                                        heldField = true
                                        focusManager.clearFocus()
                                        keyboard?.hide()
                                    },
                                    onRecorded = { audio, duration -> sendVoice(audio, duration) },
                                ),
                            ) {
                                ComposerText(
                                    value = field,
                                    onValueChange = { next ->
                                        if (!sending && !app.recorder.recording) {
                                            field = next
                                            if (next.text != draft.text) editDraft(draft.revised(text = next.text))
                                        }
                                    },
                                    hint = replyBarHint(hint, effectiveBusy, canHold),
                                    open = focused,
                                    maxLines = if (focused) 4 else 2,
                                    readOnly = sending || heldField,
                                    focus = focusRequester,
                                    start = 17.dp,
                                    // 收起又没有附件时，按钮就在这一行右边。
                                    end = if (action == ReplyAction.None || draft.files.isNotEmpty()) 17.dp else 56.dp,
                                    modifier = Modifier
                                        .focusProperties { canFocus = !heldField }
                                        .onFocusChanged { focused = it.isFocused }
                                        .semantics { contentDescription = hint },
                                )
                            }

                            if (draft.files.isNotEmpty()) Row(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(end = if (focused) 0.dp else 56.dp)
                                    .horizontalScroll(rememberScrollState())
                                    .padding(start = 14.dp, end = 14.dp, bottom = 4.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                draft.files.forEach { file ->
                                    key(file.id) {
                                        ComposerAttachment(app, file, enabled = !importing && !sending) {
                                            editDraft(draft.revised(files = draft.files - file), immediately = true)
                                        }
                                    }
                                }
                            }

                            AnimatedVisibility(
                                focused,
                                enter = expandVertically(tween(200, easing = EaseOut)) + fadeIn(tween(150)),
                                exit = shrinkVertically(tween(160, easing = EaseOut)) + fadeOut(tween(100)),
                            ) {
                                val canAdd = !importing && !sending && draft.files.size < MediaImport.MAX_ATTACHMENTS
                                val tint = if (canAdd) c.quiet else c.quiet.copy(alpha = .4f)
                                Row(Modifier.fillMaxWidth().padding(start = 5.dp, bottom = 4.dp)) {
                                    IconAct(painterResource(R.drawable.shiye_image), "加照片", tint = tint) { if (canAdd) pickAttach(true) }
                                    IconAct(painterResource(R.drawable.shiye_attach), "加文件", tint = tint) { if (canAdd) pickAttach(false) }
                                }
                            }
                        }
                        if (action != ReplyAction.None) ReplyButton(
                            action,
                            Modifier.padding(end = 4.dp, bottom = 4.dp).holdToRecord(
                                enabled = action == ReplyAction.Speak,
                                controller = app.recorder,
                                holdDelayMs = INPUT_HOLD_DELAY_MS,
                                onShortTap = {
                                    if (app.recorder.hasPermission()) speak() else microphone.launch(Manifest.permission.RECORD_AUDIO)
                                },
                                onBeforeStart = { tapped = false },
                                onRecorded = { audio, duration -> sendVoice(audio, duration) },
                            ),
                        ) {
                            when (action) {
                                ReplyAction.Send -> sendDraft()
                                ReplyAction.Stop -> stopReply()
                                ReplyAction.Wait -> app.warn("上一句还没回完，等回完再发")
                                ReplyAction.Speak -> if (app.recorder.hasPermission()) speak() else microphone.launch(Manifest.permission.RECORD_AUDIO)
                                ReplyAction.Working, ReplyAction.None -> Unit
                            }
                        }
                    }
                }
            }
        }

        // 键盘还开着时按住话筒，覆盖层停在键盘上面，不收键盘，手指下面的按钮才不会挪走。
        SunsetVoiceOverlay(
            controller = app.recorder,
            banner = when {
                app.recorder.cancelling -> "松开手指，这段不发"
                tapped -> "说完点下面，发到对话"
                else -> "松手发到对话"
            },
            modifier = Modifier.imePadding(),
            tapped = tapped,
        )
    }

    if (moreOpen) {
        RecordMoreSheet(
            app = app,
            record = record,
            close = { moreOpen = false },
            onDelete = { deleting = true },
            inTalk = inTalk,
            hasConversation = hasConversation,
            talkBusy = effectiveBusy,
            hasConclusion = hasConclusion,
            talkMessageCount = talkMessageCount,
            showHistory = showHistory,
            memoryRoute = memoryRoute,
            onToggleHistory = onToggleHistory,
            onMakeConclusion = onMakeConclusion,
            onExitSkill = onExitSkill,
            onCancelTask = onCancelTask,
        )
    }
    if (deleting) DeletePaper(app, record) { deleting = false }
}

/** 回话条右下角的按钮：没写字是话筒，写了是朱色发送，拾页在答时是停止，正在存或发时转圈。 */
@Composable
private fun ReplyButton(action: ReplyAction, modifier: Modifier, onClick: () -> Unit) {
    val c = tones
    val fill by animateColorAsState(
        when (action) {
            ReplyAction.Send, ReplyAction.Working -> c.sun
            ReplyAction.Stop -> c.act
            ReplyAction.Speak -> c.thinkOn
            else -> c.chipBg
        },
        tween(140),
        label = "reply-button",
    )
    Box(
        modifier
            .size(48.dp)
            .clip(CircleShape)
            .clickable(enabled = action != ReplyAction.Working, role = Role.Button, onClick = onClick)
            .semantics {
                contentDescription = when (action) {
                    ReplyAction.Speak -> "说一句"
                    ReplyAction.Stop -> "停止生成"
                    ReplyAction.Wait -> "发送，等拾页回完"
                    ReplyAction.Working -> "正在处理"
                    else -> "发送"
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(40.dp).drawBehind { drawCircle(fill) }, contentAlignment = Alignment.Center) {
            when (action) {
                ReplyAction.Working -> CircularProgressIndicator(Modifier.size(17.dp), strokeWidth = 2.dp, color = c.onSun)
                ReplyAction.Stop -> Box(Modifier.size(13.dp).clip(RoundedCornerShape(3.dp)).background(c.writeCardBg))
                ReplyAction.Speak -> Icon(painterResource(R.drawable.sunset_mic), null, Modifier.size(20.dp), tint = c.act)
                else -> Icon(painterResource(R.drawable.shiye_up), null, Modifier.size(20.dp), tint = if (action == ReplyAction.Send) c.onSun else c.quiet)
            }
        }
    }
}
