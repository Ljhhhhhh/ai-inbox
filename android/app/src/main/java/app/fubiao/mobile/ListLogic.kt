package app.fubiao.mobile

import org.json.JSONObject
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder

/** 列表、回顾与扫码用到的纯函数。 */

internal const val DEFAULT_PARTIAL_NOTICE = "仅读到部分正文，以下基于已取得的片段。"

/** 非失败状态下的提取说明（含 succeeded 的说明与 partial 的实际原因），兼容旧本地记录。 */
internal fun JSONObject.extractionMessage(): String {
    if (str("extraction_state") == "failed") return ""
    return str("extraction_message").trim()
        .ifEmpty { optJSONObject("extraction")?.str("message").orEmpty().trim() }
        .ifEmpty { str("extraction_error").trim() }
}

/** coverage == "partial" 时的展示原因；优先用服务端实际原因，缺失时回退默认文案。 */
internal fun JSONObject.partialCoverageNotice(): String =
    extractionMessage()
        .ifEmpty { str("reading_reason").trim() }
        .ifEmpty { optJSONObject("analysis")?.str("reason").orEmpty().trim() }
        .ifEmpty { DEFAULT_PARTIAL_NOTICE }

internal fun JSONObject.hasReadingAnalysis(): Boolean =
    str("type") == Kind.article.name && str("summary").isNotBlank() && str("coverage") != "none" &&
        str("extraction_state") != "failed" && str("processing_state") !in listOf("queued", "running", "retrying", "failed")

internal fun JSONObject.unread(): Boolean =
    canMarkReading() && opt("read") == false

internal fun JSONObject.canMarkReading(): Boolean =
    hasReadingAnalysis() && !optBoolean("archived") && str("deleted_at").isBlank() && ItemFlag.Read.supported(this)

internal fun JSONObject.assessmentMarks(): List<JSONObject> =
    objects("assessments").filter { it.str("label").isNotBlank() && it.str("level_label").isNotBlank() }

internal fun JSONObject.assessmentTone(): Int = assessmentTone(str("dimension"), str("level"),
    opt("higher_is_better") as? Boolean)

internal fun JSONObject.done(): Boolean = str("type") == "task" && str("reminder_state") == "completed"

private fun plain(value: String): String = value.trim().trimEnd('…', '。', '.', '！', '!', '？', '?').trim()

/** 标题只是正文开头（或相反）时，两处不必都显示。 */
internal fun repeats(title: String, body: String): Boolean {
    val head = plain(title)
    val text = plain(body)
    if (head.isEmpty() || text.isEmpty()) return false
    return text.startsWith(head) || head.startsWith(text)
}

/** 配对二维码的内容：shiye://pair?base_url=…&code=…。不是这种内容时返回 null。 */
internal data class PairingLink(val baseUrl: String, val code: String)

internal fun parsePairingLink(value: String): PairingLink? = runCatching {
    val uri = URI(value.trim())
    require(uri.scheme == "shiye" && uri.host == "pair")
    val query = uri.rawQuery.orEmpty().split('&').associate {
        it.substringBefore('=') to URLDecoder.decode(it.substringAfter('=', ""), "UTF-8")
    }
    val base = query["base_url"].orEmpty().trim().trimEnd('/')
    val code = query["code"].orEmpty().trim()
    val target = URI(base)
    require(code.isNotEmpty() && target.scheme in listOf("http", "https") && target.host != null && target.userInfo == null)
    PairingLink(base, code)
}.getOrNull()

private fun loopback(address: String): Boolean =
    runCatching { URI(address).host }.getOrNull().orEmpty().let { it == "localhost" || it == "127.0.0.1" || it == "::1" || it == "[::1]" }

/**
 * 「添加设备」要展示的二维码内容。服务端给的地址只在服务器本机可用时，换成本机正在用的地址；
 * 两者都是本机地址时返回 null，别的设备连不上。
 */
internal fun pairingPayload(serverUri: String, code: String, ownBase: String): String? {
    val link = parsePairingLink(serverUri)
    if (link != null && !loopback(link.baseUrl)) return serverUri
    val own = ownBase.trim().trimEnd('/')
    if (own.isEmpty() || loopback(own)) return null
    return "shiye://pair?base_url=${URLEncoder.encode(own, "UTF-8")}&code=${URLEncoder.encode(link?.code ?: code, "UTF-8")}"
}
