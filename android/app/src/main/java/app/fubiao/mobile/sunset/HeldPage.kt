package app.fubiao.mobile.sunset

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 别处删掉了这一页，手机上还有没传的内容：保留本机版本，或按删除处理。 */
@Composable
internal fun HeldPage(app: AppState, id: String) {
    val c = tones
    var shown by remember(id) { mutableStateOf<HeldContent?>(null) }
    var busy by remember(id) { mutableStateOf(false) }
    var problem by remember(id) { mutableStateOf("") }

    LaunchedEffect(id, app.data.revision) {
        // 处理完的一刻内容读出来是空的，页面保持原样直到离开。
        if (!busy) shown = withContext(Dispatchers.IO) { app.store.heldContent(id) }
    }

    fun choose(keep: Boolean) {
        if (busy) return
        busy = true
        problem = ""
        val from = app.route
        app.scope.launch {
            app.resolveHeld(id, keep).onSuccess { kept ->
                val missing = kept?.missing.orEmpty()
                app.say(when {
                    !keep -> "已按删除处理"
                    missing.isEmpty() -> "已另建一条新记录"
                    else -> "已另建一条新记录，${missing.size} 个附件没带过去"
                }, act = null)
                if (app.route == from) app.back()
            }.onFailure {
                problem = "没能处理，内容都还在。再试一次。"
                busy = false
            }
        }
    }

    TidePage(app, "别处删掉了", { if (!busy) app.back() }) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = PageSide).padding(top = 8.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val held = shown ?: return@Column
            Say("这页在别处删掉了", 20f, Modifier.semantics { heading() }, strong = true, line = 30f / 20f)
            Say("手机上还有没传的内容，没法再传到原来那条。", 15f, color = c.sub)
            if (held.words.isNotBlank()) HeldBlock { Words(held.words) }
            if (held.files.isNotEmpty()) Say(
                "记录的 ${held.files.size} 个附件在这台手机上，保留时一起带过去：${held.files.joinToString("、")}", 13.5f,
                color = c.sub, line = 20f / 13.5f)
            if (held.unsent.isNotBlank()) HeldBlock {
                Say("对话里还没发的话", 12.5f, color = c.sub, line = 18f / 12.5f)
                Words(held.unsent)
            }
            if (held.knowledge.isNotBlank()) HeldBlock {
                Say("放进知识库前改过、还没传的话", 12.5f, color = c.sub, line = 18f / 12.5f)
                Words(held.knowledge)
            }
            if (held.unsentFiles.isNotEmpty()) Say(
                "对话里还有 ${held.unsentFiles.size} 个没发的附件：${held.unsentFiles.joinToString("、")}", 13.5f,
                color = c.sub, line = 20f / 13.5f)
            if (held.missing.isNotEmpty()) Say(
                "有 ${held.missing.size} 个附件这台手机上没有原件，保留后带不过去：${held.missing.joinToString("、")}", 13.5f,
                color = c.rust, line = 20f / 13.5f)
            if (held.editing) Say("编辑页里有没保存的改动，保留时跟到新记录的编辑页。", 13.5f, color = c.sub, line = 20f / 13.5f)
            val text = listOf(held.words, held.unsent, held.knowledge).filter(String::isNotBlank).joinToString("\n\n")
            if (text.isNotBlank()) TideLink("拷贝手机上的文字", Modifier.offset(x = (-8).dp), enabled = !busy) {
                app.context.getSystemService(ClipboardManager::class.java)
                    .setPrimaryClip(ClipData.newPlainText("浮标", text))
                app.say("已拷贝", act = null)
            }
            Say("保留会另建一条新记录，附件重新上传；没发的话放在它的对话里，不会自动发出。按删除处理后，上面的文字和手机上的附件原件都会删掉。",
                13.5f, Modifier.padding(top = 6.dp), color = c.sub, line = 20f / 13.5f)
            TidePrimary("保留本机版本", Modifier.fillMaxWidth(), enabled = !busy) { choose(true) }
            TideSoft("知道了，按删除处理", Modifier.fillMaxWidth(), enabled = !busy) { choose(false) }
            if (problem.isNotBlank()) Say(problem, 13.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = c.rust)
        }
    }
}

@Composable
private fun HeldBlock(content: @Composable ColumnScope.() -> Unit) =
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(tones.field)
        .padding(horizontal = 16.dp, vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(6.dp), content = content)
