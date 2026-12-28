package app.fubiao.mobile.sunset

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import app.fubiao.mobile.R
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
    kind == Kind.idea || kind == Kind.note -> "接着聊"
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
 * 收起时左边是「更多」，卡片一行；打字时「更多」收走，「＋」并到输入和发送键同一行，没字时只占一行。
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
    voiceBannerOverride: String? = null,
    voiceTappedOverride: Boolean? = null,
    voiceTapFinishLabelOverride: String? = null,
    onVoicePanelFinishOverride: ((Boolean) -> Unit)? = null,
    edgeToEdgeTop: Boolean = false,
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
    val voiceKey = remember(id) { VoiceKeyState() }
    var attachmentsOpen by rememberSaveable(id) { mutableStateOf(false) }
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

    val camera = rememberComposerCamera(app, "reply:$id:${draftEntry.version}", canAdd = {
        !importing && !sending && app.route == startRoute && draft.files.size < MediaImport.MAX_ATTACHMENTS
    }, onImporting = { importing = it }, onError = { localError = it }) { attachment ->
        if (sending || app.route != startRoute || draft.files.size >= MediaImport.MAX_ATTACHMENTS) false else {
            editDraft(draft.revised(files = draft.files + attachment), immediately = true)
            true
        }
    }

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

    suspend fun saveVoice(audio: String, duration: Long, retry: Boolean = false): Boolean {
        if (savingVoice) return false
        savingVoice = true
        try {
            // 说完时已经不在这一页，就不替用户发，录音留着等重试。
            val sent = (retry || app.route == startRoute) && app.send(id, audioId = audio, durationMs = duration)
            if (sent) {
                onVoiceSent?.invoke()
                if (retry) app.say("已存本机，等待发送", "去看") { app.go("talk:$id") }
                if (!inTalk && app.route == startRoute) app.go("talk:$id")
            } else {
                app.receipt = Receipt("没发出去，录音已保留", "重试", good = false) {
                    app.scope.launch { saveVoice(audio, duration, retry = true) }
                }
            }
            return sent
        } finally {
            savingVoice = false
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
    fun startWriting() {
        focusRequester.requestFocus()
        keyboard?.show()
    }
    val requestMicrophone = rememberMicrophonePermission(app.recorder, ::startWriting)
    val hasMicrophone = app.recorder.hasPermission()
    BlurWithKeyboard()

    val moreAnchorRef = remember { arrayOfNulls<Rect>(1) }
    ReadFrame(app, edgeToEdgeTop = edgeToEdgeTop, dock = {
        Column {
            val errorText = localError.ifBlank { draftEntry.error }
            if (importing || errorText.isNotBlank()) {
                Say(if (importing) "正在存附件。" else errorText, 13.5f,
                    Modifier.padding(horizontal = 20.dp, vertical = 4.dp).semantics { liveRegion = LiveRegionMode.Polite },
                    color = if (importing) c.sub else c.rust)
            }

            Row(Modifier.fillMaxWidth().then(if (focused) Modifier else Modifier.padding(start = 14.dp, end = 14.dp, top = 6.dp, bottom = 7.dp)),
                verticalAlignment = Alignment.Bottom) {
                AnimatedVisibility(!focused, enter = SideIn, exit = androidx.compose.animation.ExitTransition.None) {
                    Box(Modifier.padding(end = 7.dp, bottom = 5.dp).size(48.dp)
                        .onGloballyPositioned { moreAnchorRef[0] = it.boundsInRoot() }
                        .clip(CircleShape)
                        .tideClick(base = c.field) { focusManager.clearFocus(); moreOpen = true }
                        .semantics { contentDescription = "更多" }, contentAlignment = Alignment.Center) {
                        Icon(painterResource(R.drawable.sunset_more), null, Modifier.size(20.dp), tint = c.teal)
                    }
                }
                ComposerCard(open = focused, modifier = Modifier.weight(1f), error = errorText.isNotBlank() && !importing) {
                    val canAdd = !importing && !sending && draft.files.size < MediaImport.MAX_ATTACHMENTS
                    val hold = if (hasMicrophone) Modifier.holdToRecord(
                        enabled = canHold, controller = app.recorder, holdDelayMs = VoiceHoldMillis,
                        onShortTap = ::startWriting, onBeforeStart = {
                            voiceKey.toggled = false
                            heldField = true
                            focusManager.clearFocus()
                            keyboard?.hide()
                        },
                        onRecorded = { audio, duration -> app.scope.launch { saveVoice(audio, duration) } },
                    ) else Modifier.explainMicrophoneOnHold(canHold, ::startWriting, requestMicrophone)
                    Column(
                        Modifier.fillMaxWidth().then(if (focused) Modifier.padding(horizontal = 6.dp, vertical = 5.dp) else Modifier),
                        verticalArrangement = Arrangement.spacedBy(if (focused) 4.dp else 0.dp),
                    ) {
                        if (focused && attachmentsOpen) {
                            ComposerAttachmentActions(
                                { pickAttach(true) }, { pickAttach(false) },
                                camera = camera,
                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                enabled = canAdd,
                            )
                        }
                        if (focused && draft.files.isNotEmpty()) {
                            ComposerAttachmentStrip(app, draft.files, enabled = !importing && !sending) { file ->
                                editDraft(draft.revised(files = draft.files - file), immediately = true)
                            }
                        }
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom) {
                            if (focused) {
                                Box(
                                    Modifier.size(48.dp).clip(CircleShape)
                                        .tideClick(enabled = canAdd) { attachmentsOpen = !attachmentsOpen }
                                        .semantics { contentDescription = if (attachmentsOpen) "收起附件" else "添加附件" },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Say(if (attachmentsOpen) "×" else "＋", 19f, color = if (canAdd) c.teal else c.sub, strong = true)
                                }
                            }
                            ReplyField(
                                value = field,
                                onValueChange = { next ->
                                    if (!sending && !app.recorder.recording) {
                                        field = next
                                        if (next.text != draft.text) editDraft(draft.revised(text = next.text))
                                    }
                                },
                                hint = replyBarHint(hint, effectiveBusy, canHold),
                                focused = focused,
                                hasTrailing = action != ReplyAction.None,
                                readOnly = sending || heldField,
                                focus = focusRequester,
                                modifier = Modifier.weight(1f).then(hold).focusProperties { canFocus = !heldField }
                                    .onFocusChanged {
                                        focused = it.isFocused
                                        if (!focused) attachmentsOpen = false
                                    }.semantics { contentDescription = hint },
                            )
                            val trailingPad = if (focused) Modifier else Modifier.padding(end = 4.dp, bottom = 5.dp)
                            if (action == ReplyAction.Speak) {
                                VoiceKey(
                                    VoiceRole.Speak("说一句", "松手发到对话", "再点一下发送") { audio, duration ->
                                        saveVoice(audio, duration)
                                    },
                                    voiceKey, app.recorder, trailingPad, app.scope,
                                    width = 48.dp, height = if (focused) 48.dp else 46.dp,
                                    onStart = { viaTap ->
                                        if (viaTap) { focusManager.clearFocus(); keyboard?.hide() }
                                    },
                                    onTyping = ::startWriting,
                                    onCancelled = { app.say("没有留下录音") },
                                )
                            } else if (action != ReplyAction.None) {
                                ReplyButton(action, trailingPad) {
                                    when (action) {
                                        ReplyAction.Send -> sendDraft()
                                        ReplyAction.Stop -> stopReply()
                                        ReplyAction.Wait -> app.warn("上一句还没回完，等回完再发")
                                        else -> Unit
                                    }
                                }
                            }
                        }
                        if (!focused && draft.files.isNotEmpty()) {
                            ComposerAttachmentStrip(
                                app, draft.files, enabled = !importing && !sending,
                                modifier = Modifier.padding(bottom = 6.dp),
                            ) { file ->
                                editDraft(draft.revised(files = draft.files - file), immediately = true)
                            }
                        }
                    }
                }
            }
        }
    }, overlay = {
        // 按住话筒时保留键盘，录音面板贴在键盘上面。
        VoicePanel(
            app.recorder,
            voiceBannerOverride ?: "发到这条记录的对话",
            Modifier.imePadding(),
            tapped = voiceTappedOverride ?: voiceKey.toggled,
            releaseLabel = "松手发到对话",
            tapFinishLabel = voiceTapFinishLabelOverride ?: "再点一下发送",
            onFinish = { cancel ->
                if (onVoicePanelFinishOverride != null) {
                    onVoicePanelFinishOverride(cancel)
                } else {
                    app.recorder.finishOrCancel(cancel)
                    voiceKey.toggled = false
                    if (cancel) app.say("没有留下录音")
                }
            },
        )
        if (moreOpen) {
            RecordMoreSheet(
                app = app,
                record = record,
                close = { moreOpen = false },
                onDelete = { deleting = true },
                anchor = moreAnchorRef[0],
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
    }, content = content)

    if (deleting) DeletePaper(app, record) { deleting = false }
}

/** 回话条里的输入框：和「＋」、发送键排在同一行，收放时位置不动，避免重挂载丢焦点。 */
@Composable
private fun ReplyField(
    value: TextFieldValue,
    onValueChange: (TextFieldValue) -> Unit,
    hint: String,
    focused: Boolean,
    hasTrailing: Boolean,
    readOnly: Boolean,
    focus: FocusRequester,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val start by animateDpAsState(if (focused) 4.dp else 14.dp, tween(180, easing = EaseOut), label = "reply-start")
    val end by animateDpAsState(if (focused || hasTrailing) 4.dp else 14.dp, tween(180, easing = EaseOut), label = "reply-end")
    val vertical by animateDpAsState(if (focused) 10.dp else 15.dp, tween(180, easing = EaseOut), label = "reply-vertical")
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        readOnly = readOnly,
        maxLines = if (focused) 4 else 2,
        textStyle = sayStyle(16.5f, c.body, line = 28f / 16.5f),
        cursorBrush = SolidColor(c.teal),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Default),
        modifier = modifier.focusRequester(focus),
        decorationBox = { inner ->
            HintedField(
                if (value.text.isEmpty()) ({ Say(hint, 16.5f, color = c.hint, lines = 1, line = 28f / 16.5f) }) else null,
                Modifier.padding(start = start, end = end, top = vertical, bottom = vertical),
            ) { inner() }
        },
    )
}

/** 回话条右下角的操作，位置与话筒相同。 */
@Composable
private fun ReplyButton(action: ReplyAction, modifier: Modifier, onClick: () -> Unit) {
    val c = tones
    val active = action == ReplyAction.Send || action == ReplyAction.Stop || action == ReplyAction.Working
    Box(modifier.size(48.dp).clip(CircleShape)
        .tideClick(enabled = action != ReplyAction.Working, base = if (active) c.fill else c.field,
            pressed = if (active) c.fillPressed else null, action = onClick)
        .semantics {
            contentDescription = when (action) {
                ReplyAction.Stop -> "停止生成"
                ReplyAction.Wait -> "发送，等浮标回完"
                ReplyAction.Working -> "正在处理"
                else -> "发送"
            }
        }, contentAlignment = Alignment.Center) {
        when (action) {
            ReplyAction.Working -> CircularProgressIndicator(Modifier.size(17.dp), strokeWidth = 2.dp, color = c.onFill)
            ReplyAction.Stop -> Box(Modifier.size(13.dp).clip(RoundedCornerShape(3.dp)).background(c.onFill))
            else -> Icon(painterResource(R.drawable.fubiao_up), null, Modifier.size(20.dp), tint = if (active) c.onFill else c.sub)
        }
    }
}
