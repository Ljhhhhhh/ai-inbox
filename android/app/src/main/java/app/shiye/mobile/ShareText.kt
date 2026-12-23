package app.shiye.mobile

import org.json.JSONObject

/** 能往外分享的类型。 */
internal fun JSONObject.shareable(): Boolean = Kind.from(str("type")).let { it == Kind.article || it == Kind.idea }

/** 文字分享和海报共用的内容。备注、对话和内容判断不带出去。 */
internal data class ShareParts(
    val idea: Boolean, val title: String, val body: String, val summary: String,
    val partialNotice: String, val points: List<String>, val source: String,
)

internal fun JSONObject.shareParts(): ShareParts {
    val idea = Kind.from(str("type")) == Kind.idea
    val body = if (idea) (if (has("body_text")) str("body_text") else str("original_text"))
        .ifBlank { str("transcript") }.trim() else ""
    val title = str("title").trim()
    val coverage = str("coverage")
    val summarized = str("summary").isNotBlank() && coverage != "none" && str("extraction_state") != "failed"
    return ShareParts(
        idea = idea,
        // 想法的标题常常就是正文开头，不重复。
        title = title.takeUnless { it == "帖文正文" || (body.isNotEmpty() && body.startsWith(it.trimEnd('…'))) }.orEmpty(),
        body = body,
        summary = if (summarized) str("summary").trim() else "",
        partialNotice = if (summarized && coverage == "partial") partialCoverageNotice().trimEnd('。') else "",
        points = if (!summarized) emptyList() else optJSONArray("key_points")
            ?.let { array -> (0 until array.length()).map { array.optString(it).trim() }.filter(String::isNotEmpty) }.orEmpty(),
        source = str("source_url"),
    )
}

/** 分享出去的纯文本：标题、内容提炼、要点和原文链接；想法另带正文。 */
internal fun JSONObject.shareText(): String = with(shareParts()) {
    buildList {
        if (title.isNotEmpty()) add(title)
        if (body.isNotEmpty()) add(body)
        if (summary.isNotEmpty()) add("【内容提炼】\n" + (if (partialNotice.isEmpty()) "" else "（$partialNotice）\n") + summary)
        if (points.isNotEmpty()) add("【要点】\n" + points.mapIndexed { i, point -> "${i + 1}. $point" }.joinToString("\n"))
        // 正文里已经写了链接就不再附一遍。
        if (source.isNotBlank() && source !in body) add("原文：$source")
    }.joinToString("\n\n")
}
