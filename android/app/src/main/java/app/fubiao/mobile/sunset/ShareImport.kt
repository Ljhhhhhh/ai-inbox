package app.fubiao.mobile.sunset

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import app.fubiao.mobile.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit

/** 收不下的原因。界面按它决定说什么、能做什么。 */
internal enum class ShareProblem(val message: String) {
    NoContent("这次分享里没有能收下的内容。"),
    Source("来源不允许读取"),
    Unreadable("读不到"),
    Empty("是空文件"),
    TooLarge("超过 200 MiB"),
    TooMany("超出一次 20 件"),
    TextTooLong("文字超过 20 万字，收不下。"),
    Storage("手机没能写下来。")
}

internal data class ShareFile(val uri: Uri, val name: String)

internal data class ShareIssue(val name: String, val problem: ShareProblem)

/** 读出来、还没落盘的一次分享。 */
internal data class ShareDraft(
    val text: String,
    val title: String,
    val mimeType: String?,
    val files: List<ShareFile>,
    val skipped: List<ShareIssue>
) {
    val url get() = Capture.link(text)
    val defaultKind get() = ShareIntake.defaultKind(text, files.isNotEmpty())
    val sourceBadge get() = ShareIntake.sourceBadge(text, files.size, mimeType)

    /** 不是 null 就整个收不了，把这个原因给用户。 */
    val blocked: ShareProblem?
        get() = when {
            text.length > ShareImport.MaxText -> ShareProblem.TextTooLong
            text.isBlank() && files.isEmpty() -> skipped.firstOrNull()?.problem ?: ShareProblem.NoContent
            else -> null
        }
}

internal data class ShareSaved(
    val id: String,
    /** 并进了已有的同一链接。 */
    val duplicate: Boolean,
    /** 含 U+0000，只留在本机，要修正才能传。 */
    val needsRepair: Boolean,
    val accepted: Int,
    val skipped: List<ShareIssue>,
    val failed: List<ShareIssue>
)

/** 什么都没写进库。[readable] 是能读的件数；[failed] 非空时可以带 allowPartial 再调一次。 */
internal class ShareFailure(
    val problem: ShareProblem,
    val failed: List<ShareIssue> = emptyList(),
    val readable: Int = 0,
    cause: Throwable? = null,
    reason: String = problem.message
) : Exception(
    if (failed.isEmpty()) reason else failed.joinToString("；") { "「${it.name}」${it.problem.message}" },
    cause
)

/**
 * 分享输入的边界：别的应用交来的东西，先在后台读清楚给用户看，点了收下才写。
 * 原文和备注分开存，正文和标题只来自分享来的内容。
 */
internal object ShareImport {
    const val MaxText = 200_000
    private const val MaxTitle = 500

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val running = HashMap<String, Deferred<ShareSaved>>()

    /** 切换空间时清理已完成的分享提交缓存；仍在途的写入已绑定原 Store，不打断也不串空间。 */
    internal fun clearCompleted() {
        synchronized(running) {
            running.entries.removeAll { it.value.isCompleted }
        }
    }

    /** 只读，不写任何东西。界面协程里直接调用，内部切到后台。 */
    suspend fun read(context: Context, intent: Intent): ShareDraft = withContext(Dispatchers.IO) {
        try {
            parse(context, intent)
        } catch (_: Exception) {
            // 附加内容解不开（发送方塞了认不出的对象等），当作什么都没分享。
            ShareDraft("", "", null, emptyList(), emptyList())
        }
    }

    /**
     * 写进本机。[submission] 是这一页的固定编号（小写 UUID），也是新记录的 id：
     * 双击、旋转重建后带同一编号再调，只落一次、拿到同一个结果。调用方取消等待不会打断写入。
     * 有读不到的文件时默认整次不写；用户看过件数后带 [allowPartial] 再调。
     */
    suspend fun save(
        context: Context, store: Store, draft: ShareDraft, submission: String, note: String, kind: Kind, think: Boolean,
        allowPartial: Boolean = false
    ): ShareSaved {
        val app = context.applicationContext
        return synchronized(running) {
            running[submission] ?: scope.async {
                try {
                    write(app, store, draft, submission, note.trim(), kind, think, allowPartial)
                } catch (failure: Throwable) {
                    // 没写成就忘掉这次，同一编号可以重试。
                    synchronized(running) { running.remove(submission) }
                    throw failure
                }
            }.also { running[submission] = it }
        }.await()
    }

    private fun write(
        context: Context, store: Store, draft: ShareDraft, submission: String, note: String, kind: Kind, think: Boolean,
        allowPartial: Boolean
    ): ShareSaved {
        // 进程在写完和回话之间被杀掉时，页面带着同一编号再来；这时来源可能已经读不到了。
        store.record(submission)?.let {
            return ShareSaved(submission, false, containsNullCharacter(it),
                it.objects("attachments").size + if (it.str("audio_id").isBlank()) 0 else 1, draft.skipped, emptyList())
        }
        draft.blocked?.let { throw ShareFailure(it, draft.skipped) }
        if (note.length > MaxText) throw ShareFailure(ShareProblem.TextTooLong)
        val voice = draft.mimeType?.startsWith("audio/") == true && draft.files.size == 1
        val imported = mutableListOf<DraftAttachment>()
        val failed = mutableListOf<ShareIssue>()
        var audio = ""
        val record: JSONObject
        val result: SunsetCaptureResult
        try {
            for (file in draft.files) {
                try {
                    val item = MediaImport.importUri(context, store, file.uri, forceImage = draft.mimeType?.startsWith("image/") == true)
                    imported.add(item.copy(filename = item.filename.takeLast(255)))
                } catch (ex: Exception) {
                    failed.add(ShareIssue(file.name, problemOf(ex)))
                }
            }
            if (failed.isNotEmpty() && (!allowPartial || (imported.isEmpty() && draft.text.isBlank()))) {
                throw ShareFailure(failed.first().problem, failed, imported.size)
            }
            var mime = ""
            if (voice && imported.isNotEmpty()) {
                val item = imported.single()
                audio = item.id
                check(store.attachment(audio).renameTo(store.audio(audio))) { "音频没能放好。" }
                mime = item.mimeType.takeIf { it.startsWith("audio/") && '*' !in it } ?: "audio/mp4"
            }
            record = shareRecord(submission, draft.text, draft.title, note, audio, think, kind, if (voice) emptyList() else imported)
            if (audio.isNotEmpty()) record.put("audio_mime", mime)
            // 合并范围、附言和同一编号重放都由事务收录决定。
            result = store.captureSunset(record)
            if (result is SunsetCaptureResult.Failed) throw ShareFailure(ShareProblem.Storage, reason = result.reason)
        } catch (failure: Throwable) {
            imported.forEach { store.attachment(it.id).delete() }
            if (audio.isNotEmpty()) store.audio(audio).delete()
            throw if (failure is Exception && failure !is ShareFailure) ShareFailure(ShareProblem.Storage, cause = failure) else failure
        }
        // 记录已经落盘，下面两步失败不能再改口说没存成。
        runCatching { if (store.get(Starter.Shared) != "true") store.set(Starter.Shared, "true") }
        runCatching { SyncWorker.enqueue(context, store.space) }
        val merged = result as? SunsetCaptureResult.Merged
        val id = merged?.id ?: (result as SunsetCaptureResult.Created).id
        return ShareSaved(id, merged != null, containsNullCharacter(record), imported.size, draft.skipped, failed)
    }

    private fun parse(context: Context, intent: Intent): ShareDraft {
        val action = intent.action
        val uris = LinkedHashSet<Uri>()
        var clipText = ""
        var clipHtml: String? = null
        if (action != Intent.ACTION_PROCESS_TEXT) {
            // 附加内容是别的应用写的，类型对不上就当没有。
            @Suppress("DEPRECATION")
            runCatching {
                if (action == Intent.ACTION_SEND_MULTIPLE) {
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.forEach { if (it != null) uris.add(it) }
                } else intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let(uris::add)
            }
            intent.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) {
                    val item = clip.getItemAt(i)
                    val uri = item.uri
                    if (uri?.scheme in listOf("http", "https")) {
                        if (clipText.isBlank()) clipText = uri.toString()
                    } else if (uri != null) uris.add(uri)
                    // 只取现成的文字，不顺着地址去读内容。
                    if (clipText.isBlank()) clipText = item.text?.toString()?.trim().orEmpty().takeUnless { it.startsWith("content://") }.orEmpty()
                    if (clipHtml == null) clipHtml = item.htmlText
                }
            }
        }
        val extra = intent.getCharSequenceExtra(
            if (action == Intent.ACTION_PROCESS_TEXT) Intent.EXTRA_PROCESS_TEXT else Intent.EXTRA_TEXT
        )?.toString()
        val text = ShareIntake.normalizeSharedText(extra?.takeIf { it.isNotBlank() } ?: clipText,
            intent.getStringExtra(Intent.EXTRA_HTML_TEXT) ?: clipHtml, intent.dataString)
        val title = ShareIntake.resolveTitle(
            intent.getStringExtra(Intent.EXTRA_SUBJECT), intent.getStringExtra(Intent.EXTRA_TITLE)
        ).take(MaxTitle)
        val files = mutableListOf<ShareFile>()
        val skipped = mutableListOf<ShareIssue>()
        for (uri in uris) {
            val authority = uri.authority.orEmpty().substringAfterLast('@')
            val provider = context.packageManager.resolveContentProvider(authority, 0)?.packageName
            if (!shareSourceAllowed(uri.scheme, authority, provider, context.packageName)) {
                // 不许读的来源连名字也不去问。
                skipped.add(ShareIssue(uri.lastPathSegment.orEmpty().substringAfterLast('/').ifBlank { "文件" }, ShareProblem.Source))
                continue
            }
            val (name, size) = describe(context, uri)
            val problem = if (files.size >= MediaImport.MAX_ATTACHMENTS) ShareProblem.TooMany else probe(context, uri, size)
            if (problem == null) files.add(ShareFile(uri, name)) else skipped.add(ShareIssue(name, problem))
        }
        return ShareDraft(text, title, intent.type, files, skipped)
    }

    /** 来源给的文件名和大小；问不到就用地址末段、大小记 -1。 */
    private fun describe(context: Context, uri: Uri): Pair<String, Long> {
        var name = ""
        var size = -1L
        runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (!it.moveToFirst()) return@use
                val named = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sized = it.getColumnIndex(OpenableColumns.SIZE)
                if (named >= 0) name = it.getString(named).orEmpty().takeLast(255)
                if (sized >= 0 && !it.isNull(sized)) size = it.getLong(sized)
            }
        }
        return name.ifBlank { uri.lastPathSegment.orEmpty().substringAfterLast('/').ifBlank { "文件" } } to size
    }

    /** 打得开才算能收；大小已知就当场拦下超限的。 */
    private fun probe(context: Context, uri: Uri, declared: Long): ShareProblem? = try {
        val length = context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length }
        when {
            length == null -> ShareProblem.Unreadable
            maxOf(length, declared) > MediaImport.MAX_ATTACHMENT_BYTES -> ShareProblem.TooLarge
            else -> null
        }
    } catch (_: Exception) {
        ShareProblem.Unreadable
    }

    private fun problemOf(ex: Exception): ShareProblem {
        val message = ex.message.orEmpty()
        return when {
            "200 MiB" in message -> ShareProblem.TooLarge
            "空文件" in message -> ShareProblem.Empty
            "ENOSPC" in message -> ShareProblem.Storage
            else -> ShareProblem.Unreadable
        }
    }
}

/** 只读别的应用交过来的内容地址。文件路径和自己名下的地址能指向本机数据库，一律不读。 */
internal fun shareSourceAllowed(scheme: String?, authority: String, provider: String?, own: String): Boolean =
    scheme == "content" && authority.isNotEmpty() && provider != own && authority != own && !authority.startsWith("$own.")

/** 原文和备注分开放：正文、链接和标题只看分享来的东西。 */
internal fun shareRecord(
    id: String, text: String, title: String, note: String, audio: String, think: Boolean, kind: Kind,
    attachments: List<DraftAttachment>
): JSONObject {
    val record = Capture.record(text, title, audio, think, kind, attachments).put("id", id)
    if (note.isNotBlank()) record.put("note", note)
    // 备注里写的时间照样给个建议，在待办页确认了才生效。
    if (kind == Kind.task && record.str("reminder_state") != "proposed") {
        Capture.suggested(note, ZonedDateTime.now())?.let {
            record.put("reminder_state", "proposed").put("proposed_at", it.toInstant().truncatedTo(ChronoUnit.SECONDS).toString())
        }
    }
    return record
}
