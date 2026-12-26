package app.fubiao.mobile.sunset

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import java.util.Locale

internal fun chineseDictationLanguage(installed: List<String>, preferred: String): String? {
    val chinese = installed.filter { Locale.forLanguageTag(it).language == "zh" }
    return chinese.firstOrNull { it.equals(preferred, ignoreCase = true) } ?: chinese.firstOrNull()
}

/** 一次听写只填一次；取消之后到的结果不要。 */
internal class AskVoiceDraft(private val fill: (String) -> Unit) {
    private var closed = false

    fun result(value: String) {
        val words = value.trim()
        if (closed || words.isEmpty()) return
        closed = true
        fill(words)
    }

    fun cancel() { closed = true }
}

internal class AskDictation(private val context: Context) {
    var language by mutableStateOf<String?>(null)
        private set
    var permissionGranted by mutableStateOf(false)
        private set
    val ready get() = language != null && permissionGranted
    var listening by mutableStateOf(false)
        private set
    var problem by mutableStateOf("")
    var requestPermission: () -> Unit = {}
    private var probe: SpeechRecognizer? = null
    private var recognizer: SpeechRecognizer? = null
    private var draft: AskVoiceDraft? = null
    private var alive = false

    fun attach() {
        alive = true
        if (Build.VERSION.SDK_INT < 33) return
        if (!SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) return
        val preferred = Locale.getDefault().takeIf { it.language == "zh" }?.toLanguageTag() ?: "zh-CN"
        runCatching {
            val engine = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
            probe = engine
            engine.setRecognitionListener(AskRecognition({}, {}))
            engine.checkRecognitionSupport(intent(preferred), context.mainExecutor, object : RecognitionSupportCallback {
                override fun onSupportResult(support: RecognitionSupport) {
                    if (alive) language = chineseDictationLanguage(support.installedOnDeviceLanguages, preferred)
                }
                override fun onError(error: Int) { if (alive) language = null }
            })
        }
    }

    fun refreshPermission() {
        permissionGranted = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
    }

    fun begin(fill: (String) -> Unit): Boolean {
        val installed = language ?: return false
        // 上一次点了结束还没等到结果，又点开始：以这一次为准。
        if (draft != null) cancel()
        refreshPermission()
        if (!permissionGranted) return false
        problem = ""
        val turn = AskVoiceDraft(fill)
        draft = turn
        listening = true
        return runCatching {
            val engine = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
            recognizer = engine
            engine.setRecognitionListener(AskRecognition(
                success = { text -> if (draft === turn) received(turn, text) },
                failure = { error -> if (draft === turn) failed(error) }
            ))
            engine.startListening(intent(installed))
        }.onFailure { fail("暂时不能听写，直接写下问题。") }.isSuccess
    }

    /** 再点一下话筒：停止收音，字随后到。 */
    fun finish() {
        if (!listening) return
        listening = false
        runCatching { recognizer?.stopListening() }.onFailure { fail("这次没听清，可以直接写。") }
    }

    fun cancel() {
        draft?.cancel()
        draft = null
        listening = false
        runCatching { recognizer?.cancel() }
        closeRecognizer()
    }

    private fun closeRecognizer() {
        runCatching { recognizer?.destroy() }
        recognizer = null
    }

    fun dispose() {
        alive = false
        cancel()
        runCatching { probe?.destroy() }
        probe = null
    }

    private fun received(turn: AskVoiceDraft, text: String) {
        if (text.isBlank()) {
            fail("这次没听清，可以直接写。")
            return
        }
        turn.result(text)
        draft = null
        listening = false
        closeRecognizer()
    }

    private fun failed(error: Int) {
        if (error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE || error == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED) {
            language = null
        }
        fail("这次没听清，可以直接写。")
    }
    private fun fail(message: String) { cancel(); problem = message }

    private fun intent(tag: String) = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE, tag)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
        .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
}

private class AskRecognition(private val success: (String) -> Unit, private val failure: (Int) -> Unit) : RecognitionListener {
    override fun onResults(results: Bundle?) =
        success(results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty())
    override fun onError(error: Int) = failure(error)
    override fun onReadyForSpeech(params: Bundle?) = Unit
    override fun onBeginningOfSpeech() = Unit
    override fun onRmsChanged(rmsdB: Float) = Unit
    override fun onBufferReceived(buffer: ByteArray?) = Unit
    override fun onEndOfSpeech() = Unit
    override fun onPartialResults(partialResults: Bundle?) = Unit
    override fun onEvent(eventType: Int, params: Bundle?) = Unit
}

@Composable
internal fun rememberAskDictation(): AskDictation {
    val context = LocalContext.current
    val dictation = remember(context) { AskDictation(context) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        dictation.refreshPermission()
        dictation.problem = if (granted) "可以点话筒听写了。" else "请直接写下问题。"
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(dictation, lifecycle) {
        dictation.requestPermission = { permission.launch(Manifest.permission.RECORD_AUDIO) }
        dictation.attach()
        dictation.refreshPermission()
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) dictation.cancel()
            if (event == Lifecycle.Event.ON_RESUME) dictation.refreshPermission()
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            dictation.dispose()
        }
    }
    return dictation
}
