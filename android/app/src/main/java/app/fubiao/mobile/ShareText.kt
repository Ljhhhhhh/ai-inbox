package app.fubiao.mobile

import org.json.JSONObject

/** 分享图和分享预览共用的内容。备注、对话和内容判断不带出去。 */
internal data class ShareParts(
    val idea: Boolean, val title: String, val body: String, val summary: String,
    val partialNotice: String, val points: List<String>, val source: String,
)

/** 提炼出的要点。没有正文或提取失败时不给。 */
internal fun JSONObject.keyPoints(): List<String> {
    if (str("summary").isBlank() || str("coverage") == "none" || str("extraction_state") == "failed") return emptyList()
    val points = optJSONArray("key_points") ?: return emptyList()
    return (0 until points.length()).map { points.optString(it).trim() }.filter(String::isNotEmpty)
}
