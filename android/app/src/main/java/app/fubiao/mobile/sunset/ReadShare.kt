package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONObject

/** 可勾选外发的安全字段。备注、对话、内容判断和原始音频永远不在列表内。 */
internal enum class ShareField(val label: String) {
    Title("标题"),
    Body("记录文字"),
    Summary("提炼"),
    Points("要点"),
    Source("原文出处");

    val bit: Int get() = 1 shl ordinal
    fun isSelected(mask: Int): Boolean = mask and bit != 0
}

/**
 * 海报预览、实际导出图片和纯文本分享的唯一安全数据来源。
 * 覆盖文章、想法、待办和语音/文字笔记四种类型。
 */
internal data class ShareableContent(
    val kind: Kind,
    val title: String,
    val body: String,
    val summary: String,
    val partialNotice: String,
    val points: List<String>,
    val source: String,
    /** 历史记录正文或标题混有备注时，明确告知用户已省去不确定部分。 */
    val omittedNotice: String = "",
) {
    val availableFields: List<ShareField>
        get() = buildList {
            if (title.isNotBlank()) add(ShareField.Title)
            if (body.isNotBlank()) add(ShareField.Body)
            if (summary.isNotBlank()) add(ShareField.Summary)
            if (points.isNotEmpty()) add(ShareField.Points)
            if (source.isNotBlank()) add(ShareField.Source)
        }

    /** 默认勾选：文章已有要点时默认先展示要点而不重复铺满提炼；其余安全字段默认全选。 */
    val defaultMask: Int
        get() = availableFields
            .filterNot { it == ShareField.Summary && points.isNotEmpty() }
            .sumOf { it.bit }

    val hasAnyContent: Boolean
        get() = availableFields.isNotEmpty()

    /** 按用户勾选字段过滤，海报预览、导出图与纯文本共用同一份过滤结果。 */
    fun select(mask: Int): ShareableContent = copy(
        title = title.takeIf { ShareField.Title.isSelected(mask) }.orEmpty(),
        body = body.takeIf { ShareField.Body.isSelected(mask) }.orEmpty(),
        summary = summary.takeIf { ShareField.Summary.isSelected(mask) }.orEmpty(),
        points = points.takeIf { ShareField.Points.isSelected(mask) }.orEmpty(),
        source = source.takeIf { ShareField.Source.isSelected(mask) }.orEmpty(),
        partialNotice = partialNotice.takeIf {
            ShareField.Summary.isSelected(mask) || ShareField.Points.isSelected(mask)
        }.orEmpty(),
    )

    /** 海报标题：文章自动补书名号，其余保持原文。 */
    val posterTitle: String
        get() = when {
            title.isBlank() -> ""
            kind == Kind.article -> if (title.startsWith("《")) title else "《$title》"
            else -> title
        }

    /** 导出纯文本。严格只从当前已选安全字段拼接，绝不回读原记录。 */
    fun toPlainText(): String = buildList {
        if (title.isNotBlank()) add(title)
        if (body.isNotBlank()) add(body)
        if (summary.isNotBlank()) {
            val head = if (partialNotice.isBlank()) "" else "（$partialNotice）\n"
            add("【内容提炼】\n$head$summary")
        }
        if (points.isNotEmpty()) {
            val head = if (summary.isBlank() && partialNotice.isNotBlank()) "（$partialNotice）\n" else ""
            add("【要点】\n$head" + points.mapIndexed { i, point -> "${i + 1}. $point" }.joinToString("\n"))
        }
        if (source.isNotBlank() && source !in body) add("原文：$source")
    }.joinToString("\n\n")

    /** 适配现有海报渲染入参（不修改 M/ShareText.kt）。 */
    fun toShareParts(decorateArticleTitle: Boolean = true): ShareParts = ShareParts(
        idea = kind != Kind.article,
        title = if (decorateArticleTitle) posterTitle else title,
        body = body,
        summary = summary,
        partialNotice = partialNotice,
        points = points,
        source = source,
    )
}

internal sealed interface ReadShareResult {
    data class Ready(val content: ShareableContent) : ReadShareResult
    data class Unavailable(val reason: String, val omittedMixedNote: Boolean = false) : ReadShareResult
}

internal data class SafeBodyOutcome(
    val text: String,
    val omittedUncertain: Boolean,
    val droppedEntireBody: Boolean,
)

private val GenericAutoTitles = setOf("帖文正文", "语音记录", "图片记录", "随手记", "分享的链接")

/**
 * 构建一条记录的安全可分享内容（文章、想法、待办、语音/文字笔记均适用）。
 *
 * 保证：
 * 1. 绝不包含 `note`、`capture_notes`、对话消息、内容判断或原始音频。
 * 2. 尊重用户显式清空的 `body_text`（字段存在且为空时不回退到 `transcript` 或 `original_text`）。
 * 3. 兼容旧版 `ShareActivity` 拼接正文与备注的历史记录：能可靠分离尾部备注时去掉备注并告知，
 *    无法可靠分离时省去整段不确定正文并告知。
 * 4. 没有任何安全字段剩余时返回 [ReadShareResult.Unavailable] 及明确原因。
 */
internal fun buildReadShare(record: JSONObject): ReadShareResult {
    val kind = Kind.from(record.str("type"))
    val privateNotes = collectPrivateNotes(record)
    val cleared = record.has("body_text") && record.str("body_text").isBlank()
    val omittedReasons = mutableListOf<String>()

    // 原始输入里去掉备注后剩下的，才能确定是分享来的公开内容。
    val publicPart = privateNotes.fold(record.str("original_text")) { rest, note -> rest.replace(note, "") }

    val rawTitle = record.str("title").trim()
    val titleMixed = containsPrivateNote(rawTitle, privateNotes) ||
        (record.str("title_source") != "user" && cutFromNote(rawTitle, privateNotes, publicPart))
    val safeTitleCandidate = if (titleMixed) "" else cleanShareTitle(record, rawTitle, privateNotes, cleared)
    if (titleMixed) omittedReasons += "标题含备注内容，已默认省去"

    // 只在备注里写过的链接也是备注。
    val rawSource = record.str("source_url").trim()
    val safeSource = rawSource.takeUnless { url -> privateNotes.any { url in it } && url !in publicPart }.orEmpty()

    var body = ""
    var omittedMixedBody = false
    if (kind != Kind.article) {
        val bodyOutcome = extractSafePublicBody(record, privateNotes, cleared)
        body = bodyOutcome.text
        if (bodyOutcome.omittedUncertain) {
            omittedMixedBody = true
            omittedReasons += if (bodyOutcome.droppedEntireBody) {
                "原记录正文与备注混在一起，无法可靠分开，已默认省去正文"
            } else {
                "原记录正文尾部混有备注，已省去备注部分，发前请核对"
            }
        }
    }

    // 正文清空后，照旧正文生成的提炼也不再带出。
    val analysisReady = hasShareableAnalysis(record) && !(cleared && kind != Kind.article)
    // 提炼时模型读过收录附言，原样带出附言的句子不进分享。
    val rawSummary = if (analysisReady) record.str("summary").trim() else ""
    val summary = rawSummary.takeUnless { containsPrivateNote(it, privateNotes) }.orEmpty()
    val rawPoints = if (!analysisReady) emptyList() else record.optJSONArray("key_points")
        ?.let { arr -> (0 until arr.length()).map { arr.optString(it).trim() }.filter(String::isNotEmpty) }
        .orEmpty()
    val points = rawPoints.filterNot { containsPrivateNote(it, privateNotes) }
    if (summary != rawSummary || points.size != rawPoints.size) omittedReasons += "提炼里带有备注原话，已省去那几句"
    val partialNotice = if (analysisReady && record.str("coverage") == "partial") {
        record.partialCoverageNotice().trimEnd('。')
    } else ""

    // 标题与正文开头完全重复时，只留一份，避免海报与纯文本重复两遍。
    val title = safeTitleCandidate.takeUnless { candidate ->
        candidate.isBlank() || (body.isNotEmpty() && repeatsStart(candidate, body))
    }.orEmpty()

    // 若待办/笔记正文与标题一致，正文不重复；保留标题作为简明内容。
    val finalBody = if (title.isNotEmpty() && body.isNotEmpty() && repeats(title, body)) "" else body

    val content = ShareableContent(
        kind = kind,
        title = title,
        body = finalBody,
        summary = summary,
        partialNotice = partialNotice,
        points = points,
        source = safeSource,
        omittedNotice = omittedReasons.distinct().joinToString("；"),
    )

    if (content.hasAnyContent) {
        return ReadShareResult.Ready(content)
    }

    val reason = when {
        omittedMixedBody || (titleMixed && safeTitleCandidate.isBlank()) ->
            "原记录正文或标题与备注混在一起，无法可靠分开，没有可安全分享的内容。"
        // 只有附件的记录正文本来就空，原来有过字才算清空。
        cleared && listOf("original_text", "local_original_text", "transcript").any { record.str(it).isNotBlank() } ->
            "你已经清空了这条记录的正文，没有可分享的内容。"
        record.str("audio_id").isNotBlank() ->
            "这条语音还没有可分享的文字，原始录音不会自动带出。"
        record.objects("attachments").isNotEmpty() ->
            "这条记录目前只有附件或备注，没有可安全分享的文字。"
        privateNotes.isNotEmpty() ->
            "这条记录只有私人备注，不会带出去。"
        else ->
            "这一页目前没有可分享的内容。"
    }
    return ReadShareResult.Unavailable(reason = reason, omittedMixedNote = omittedMixedBody || titleMixed)
}

internal fun canShareSunsetRecord(record: JSONObject): Boolean =
    buildReadShare(record) is ReadShareResult.Ready

internal fun collectPrivateNotes(record: JSONObject): List<String> = buildList {
    record.str("note").trim().takeIf(String::isNotBlank)?.let(::add)
    (record.objects("capture_notes") + record.objects("local_capture_notes")).forEach { entry ->
        entry.str("text").trim().takeIf(String::isNotBlank)?.let(::add)
    }
}.distinct()

internal fun cleanShareTitle(
    record: JSONObject,
    rawTitle: String,
    privateNotes: List<String>,
    bodyExplicitlyCleared: Boolean,
): String {
    val trimmed = rawTitle.trim()
    if (trimmed.isBlank() || trimmed in GenericAutoTitles) return ""
    if (containsPrivateNote(trimmed, privateNotes)) {
        // 标题里混入私密备注时宁可整段省去，不靠猜测裁剪。
        return ""
    }
    val userTitle = record.str("title_source") == "user"
    if (bodyExplicitlyCleared && !userTitle) {
        val orig = record.str("original_text").trim()
        val transcript = record.str("transcript").trim()
        if ((orig.isNotBlank() && repeatsStart(trimmed, orig)) ||
            (transcript.isNotBlank() && repeatsStart(trimmed, transcript))
        ) {
            return ""
        }
    }
    return trimmed
}

internal fun extractSafePublicBody(
    record: JSONObject,
    privateNotes: List<String>,
    bodyExplicitlyCleared: Boolean,
): SafeBodyOutcome {
    if (bodyExplicitlyCleared) {
        return SafeBodyOutcome(text = "", omittedUncertain = false, droppedEntireBody = false)
    }
    val rawBody = if (record.has("body_text")) {
        record.str("body_text").trim()
    } else {
        record.str("original_text").trim().ifBlank { record.str("transcript").trim() }
    }
    if (rawBody.isBlank()) {
        return SafeBodyOutcome(text = "", omittedUncertain = false, droppedEntireBody = false)
    }
    if (privateNotes.isEmpty()) {
        return SafeBodyOutcome(text = rawBody, omittedUncertain = false, droppedEntireBody = false)
    }

    var current = rawBody
    var strippedAny = false
    // 先剥离旧版 ShareActivity.buildRecord 明确拼接在尾部的 "\n\n$note"（或 "\n$note"）。
    var changed = true
    while (changed && current.isNotBlank()) {
        changed = false
        for (note in privateNotes) {
            when {
                current == note -> return SafeBodyOutcome("", omittedUncertain = true, droppedEntireBody = true)
                current.endsWith("\n\n$note") -> {
                    current = current.removeSuffix("\n\n$note").trimEnd()
                    strippedAny = true
                    changed = true
                }
                current.endsWith("\n$note") -> {
                    current = current.removeSuffix("\n$note").trimEnd()
                    strippedAny = true
                    changed = true
                }
            }
        }
    }

    // 剥离尾部后如果仍包含任何备注（多行备注按行核对），说明无法可靠分离，省去整段正文。
    val noteLines = privateNotes.flatMap { it.lines() }.map(String::trim).filter { it.length >= 4 }.toSet()
    if (containsPrivateNote(current, privateNotes) || current.lines().any { it.trim() in noteLines }) {
        return SafeBodyOutcome(text = "", omittedUncertain = true, droppedEntireBody = true)
    }
    return SafeBodyOutcome(
        text = current.trim(),
        omittedUncertain = strippedAny,
        droppedEntireBody = current.isBlank() && strippedAny,
    )
}

/** 旧分享页会从备注里截出标题：某一行开头、或「提醒我」后面那半句。 */
private fun cutFromNote(title: String, privateNotes: List<String>, publicPart: String): Boolean {
    val stem = title.trimEnd('…').trim()
    if (stem.length < 2 || stem in publicPart) return false
    return privateNotes.any { note ->
        note.lines().any { line -> line.trim().startsWith(stem) || line.substringAfter("提醒我", "").trim().startsWith(stem) }
    }
}

private fun containsPrivateNote(text: String, privateNotes: List<String>): Boolean {
    if (text.isBlank() || privateNotes.isEmpty()) return false
    val lines = text.lines().map(String::trim)
    return privateNotes.any { note ->
        text == note ||
            text.endsWith("\n\n$note") ||
            text.endsWith("\n$note") ||
            lines.any { it == note } ||
            (note.length >= 4 && note in text)
    }
}

private fun hasShareableAnalysis(record: JSONObject): Boolean {
    val state = record.str("processing_state")
    if (state in setOf("queued", "running", "retrying", "failed", "cancelled")) return false
    if (record.str("extraction_state") == "failed") return false
    if (record.str("coverage") == "none") return false
    val summary = record.str("summary").trim()
    if (summary.isBlank()) return false
    val analyzedSnapshot = record.optJSONObject("analysis")?.str("snapshot_id").orEmpty()
    val currentSnapshot = record.str("snapshot_id")
    if (analyzedSnapshot.isNotBlank() && analyzedSnapshot != currentSnapshot) return false
    return true
}

private fun repeatsStart(title: String, body: String): Boolean {
    val cleanTitle = title.trim().trimEnd('…')
    if (cleanTitle.isEmpty()) return false
    return body.startsWith(cleanTitle) || repeats(cleanTitle, body)
}
