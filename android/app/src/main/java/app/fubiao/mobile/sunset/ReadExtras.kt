package app.fubiao.mobile.sunset

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import kotlinx.coroutines.launch
import org.json.JSONObject

/** 收下时的原话和现在的记录文字。和链接一样、彼此一样的不重复列。 */
internal fun originalInputs(record: JSONObject): List<Pair<String, String>> {
    val source = record.str("source_url").trim()
    val original = record.str("original_text").trim()
    val body = record.str("body_text").trim()
    return buildList {
        if (record.str("audio_id").isBlank() && body.isNotEmpty() && body != source && body != original) add("记录文字" to body)
        if (original.isNotEmpty() && original != source && (original != body || source.isNotEmpty())) add("原始输入" to original)
    }
}

/**
 * 收下时带来的东西都能在这里核对：原话、本机保留的原始输入、附件和录音。
 * 什么都没有时不占位置。
 */
@Composable
internal fun RecordSources(app: AppState, record: JSONObject, modifier: Modifier = Modifier) {
    val id = record.str("id")
    val audio = record.str("audio_id")
    val inputs = originalInputs(record)
    val warning = record.str("input_warning")
    val preserved = record.str("local_original_text")
    val files = record.objects("attachments")
    val extraAudio = files.filter { it.str("kind") == "audio" && it.str("id") != audio }
    val others = files.filter { it.str("kind") != "audio" }
    if (inputs.isEmpty() && warning.isBlank() && preserved.isBlank() && files.isEmpty() && audio.isBlank()) return

    val player = rememberRecordingPlayer(app.recorder.recording)
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        inputs.forEach { (label, text) ->
            TintCard(Tint.Mint) {
                Heading(label, color = tones.teal)
                SelectionContainer { Words(text) }
            }
        }
        if (warning.isNotBlank()) Say(warning, 14f, color = tones.fair)
        if (preserved.isNotBlank()) {
            var open by rememberSaveable(id) { mutableStateOf(false) }
            ExpandLink(if (open) "收起本机原始输入" else "查看本机原始输入", open, Flush) { open = !open }
            if (open) {
                Say("用 ␀ 标出原来的空字符。", 14f, color = tones.sub)
                SelectionContainer { Words(preserved.replace('\u0000', '␀'), line = 28f / 16.5f) }
            }
        }
        if (others.isNotEmpty()) {
            Heading("附件")
            AttachmentsGallery(others, app.store, app.network, app::warn)
        }
        if (audio.isNotBlank()) {
            Heading("原话录音")
            FullVoicePlayer(app, record, player)
            TranscriptState(app, record)
        }
        extraAudio.forEach { file ->
            val audioId = file.str("id")
            val length = file.optLong("duration_ms")
            CompactVoicePlayer(player.stateFor(audioId, length), {
                player.toggle(audioId, length) { resolveRecordingFile(app, audioId) }
            }, caption = file.str("filename"))
        }
    }
}

/**
 * 想法、笔记和待办用：改过字以后，最初写的那份收在一句话后面；没传上去的修改给出原因和修正入口。
 */
@Composable
internal fun RecordOrigin(app: AppState, record: JSONObject, shown: String, modifier: Modifier = Modifier) {
    val id = record.str("id")
    val first = record.str("local_original_text").ifBlank { record.str("original_text") }.trim()
    val pending = app.data.pendingOf(id).filter { it.kind !in setOf("processing", "manual") }
    var open by rememberSaveable(id) { mutableStateOf(false) }
    fun same(a: String, b: String) = a.filterNot(Char::isWhitespace) == b.filterNot(Char::isWhitespace)
    Column(modifier.fillMaxWidth()) {
        if (first.isNotEmpty() && !same(first, shown) && first != record.str("source_url").trim()) {
            Column(Modifier.padding(horizontal = Margin).padding(top = 12.dp)) {
                ExpandLink(if (open) "收起最初写的" else "看最初写的", open, Flush) { open = !open }
                if (open) {
                    if ('\u0000' in first) Say("用 ␀ 标出原来的空字符。", 14f, color = tones.sub)
                    TintCard(Tint.Mint) {
                        Heading("你写过", color = tones.teal)
                        SelectionContainer { Words(first.replace('\u0000', '␀')) }
                    }
                }
            }
        }
        ReadingSyncProblem(app, record, pending)
    }
}

/** 转写的结果、失败原因和重试入口。 */
@Composable
private fun TranscriptState(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val scope = rememberCoroutineScope()
    val transcript = record.str("transcript").trim()
    val state = record.str("transcript_state")
    val error = record.str("transcript_error")
    val queued = app.data.pendingOf(id).any { it.kind == "processing" && it.error.isBlank() }
    val failed = state == "failed" || state == "unavailable"
    val note = when {
        queued -> "已排队，等服务器重新转写"
        error.isNotBlank() -> error
        failed -> "这段录音没有转成文字。"
        transcript.isNotEmpty() -> ""
        !app.data.paired -> "录音已存本机，连接服务器后可以转写。"
        state == "queued" || state == "running" -> "正在转写"
        else -> "传上去以后会转成文字。"
    }
    if (note.isNotBlank()) Say(note, 14f, color = if (failed && !queued) tones.rust else tones.sub)
    if (transcript.isNotEmpty() && transcript != record.str("body_text").trim()) {
        Heading("机器转写")
        SelectionContainer { Words(transcript, line = 28f / 16.5f) }
    }
    if (failed && !queued && app.data.paired) TideLink("重试转写", TideLinkFlush) {
        scope.launch {
            app.write { app.network.queue("POST", "/items/$id/reprocess", json("stage" to "transcribe"), id, "processing") }
                .onSuccess { app.say("已排队，等服务器处理", act = null) }
                .onFailure { app.warn("没能排队，请再试一次") }
        }
    }
}
