package app.shiye.mobile

import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.UUID

fun uuid(): String = UUID.randomUUID().toString()
fun now(): String = Instant.now().truncatedTo(java.time.temporal.ChronoUnit.SECONDS).toString()
fun json(vararg fields: Pair<String, Any?>): JSONObject = JSONObject().apply {
    fields.forEach { (key, value) -> put(key, value ?: JSONObject.NULL) }
}
fun JSONObject.str(key: String): String = if (isNull(key)) "" else optString(key)
fun JSONObject.objects(key: String): List<JSONObject> = optJSONArray(key).objects()
fun JSONArray?.objects(): List<JSONObject> = if (this == null) emptyList() else
    (0 until length()).mapNotNull(::optJSONObject)
fun JSONObject.copy(): JSONObject = JSONObject(toString())
// 旧版离线队列只有 created_at；这个时间就是当时的收录时间。
internal fun JSONObject.captureTime(): String = str("captured_at").ifBlank { str("created_at") }

fun JSONObject.active(): Boolean = str("type") == "task" && str("reminder_state") == "scheduled" && str("deleted_at").isEmpty()
fun JSONObject.searchBody(): String = buildList {
    for (field in listOf("title", "body_text", "original_text", "source_url", "summary", "snapshot", "note")) {
        add(str(field))
    }
    if (str("body_text").isNotBlank()) add(str("transcript"))
}.joinToString(" ") + objects("messages").joinToString(" ") { it.str("text") } +
    objects("paragraphs").joinToString(" ") { it.str("text") }
fun epoch(value: String): Long? = runCatching { Instant.parse(value).toEpochMilli() }.getOrNull()

enum class Kind(val label: String) {
    article("阅读"), idea("想法"), task("待办"), note("笔记");

    companion object {
        fun from(value: String): Kind = entries.firstOrNull { it.name == value } ?: note
    }
}

object Capture {
    private val links = Regex("""https?://[^\s<>《》“”]+""", RegexOption.IGNORE_CASE)
    private val task = Regex("提醒我|记得|待办|别忘了|要记得")
    private val time = Regex("""(今天|明天|后天)?\s*(凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*(\d{1,2})(?:[:：](\d{2})|点(半|\d{1,2})?)""")
    private val spokenHour = Regex("(?<=今天|明天|后天|凌晨|早上|上午|中午|下午|傍晚|晚上)\\s*(十二|十一|十|九|八|七|六|五|四|三|两|二|一)点")
    private val spokenHours = mapOf("十二" to 12, "十一" to 11, "十" to 10, "九" to 9, "八" to 8, "七" to 7, "六" to 6,
        "五" to 5, "四" to 4, "三" to 3, "两" to 2, "二" to 2, "一" to 1)

    /** 「下午三点」换成「下午3点」。只认跟在日子或时段后面的数字，避免把「三点建议」当成钟点。 */
    private fun arabicHours(text: String): String = spokenHour.replace(
        text.replace("今晚", "今天晚上").replace("明晚", "明天晚上").replace("明早", "明天早上")
    ) { "${spokenHours.getValue(it.groupValues[1])}点" }

    fun link(text: String): String = links.find(text)?.value?.trimEnd('。', '，', '！', '？', '.', ',', ')', '）').orEmpty()

    /** 用户没有选类型时：带链接的是阅读，其余都是想法。 */
    fun defaultKind(text: String): Kind = if (link(text).isNotEmpty()) Kind.article else Kind.idea

    fun source(url: String): String {
        val host = runCatching { URI(url).host.orEmpty().lowercase() }.getOrDefault("")
        return when {
            host == "mp.weixin.qq.com" -> "wechat"
            host in listOf("twitter.com", "www.twitter.com", "mobile.twitter.com", "x.com", "www.x.com", "mobile.x.com", "t.co", "fxtwitter.com", "vxtwitter.com") -> "x"
            host in listOf("github.com", "www.github.com") -> "github"
            host in listOf("xiaohongshu.com", "www.xiaohongshu.com", "xhslink.com", "xhslink.cn", "rednote.com", "www.rednote.com") -> "xiaohongshu"
            host in listOf("douyin.com", "www.douyin.com", "iesdouyin.com", "www.iesdouyin.com", "v.douyin.com") -> "douyin"
            host in listOf("bilibili.com", "www.bilibili.com", "m.bilibili.com", "b23.tv") -> "bilibili"
            else -> "web"
        }
    }

    fun sourceLabel(source: String): String = when (source) {
        "wechat" -> "公众号"
        "x" -> "X"
        "github" -> "GitHub"
        "xiaohongshu" -> "小红书"
        "douyin" -> "抖音"
        "bilibili" -> "B站"
        "web" -> "网页"
        "voice", "audio" -> "语音"
        "image" -> "图片"
        "file" -> "文件"
        else -> "文字"
    }

    fun dedupKey(url: String): String {
        val uri = runCatching { URI(url).normalize() }.getOrNull() ?: return url
        val host = uri.host?.lowercase() ?: return url
        val query = uri.rawQuery.orEmpty().split('&').filter { part ->
            part.isNotBlank() && !part.substringBefore('=').startsWith("utm_")
        }.joinToString("&")
        val port = if (uri.port == -1) "" else ":${uri.port}"
        return "${uri.scheme.lowercase()}://$host$port${uri.rawPath.ifBlank { "/" }}" +
            if (query.isEmpty()) "" else "?$query"
    }

    fun suggested(text: String, current: ZonedDateTime): ZonedDateTime? {
        val sentence = arabicHours(text)
        val relative = Regex("""(\d{1,4})\s*(分钟|小时)后""").find(sentence)
        if (relative != null) {
            val amount = relative.groupValues[1].toLong()
            if (amount > 0) return if (relative.groupValues[2] == "分钟")
                current.plusMinutes(amount) else current.plusHours(amount)
        }
        val days = when {
            "后天" in sentence -> 2L
            "明天" in sentence -> 1L
            else -> 0L
        }
        val match = time.find(sentence)
        val dayPart = listOf("凌晨", "早上", "上午", "中午", "下午", "傍晚", "晚上")
            .firstOrNull { it in sentence }
        val hour = match?.groupValues?.get(3)?.toIntOrNull()
        val minute = match?.groupValues?.drop(4)?.firstOrNull(String::isNotBlank)
            ?.let { if (it == "半") 30 else it.toIntOrNull() } ?: 0
        val adjusted = when {
            hour != null && hour in 1..11 && dayPart in listOf("中午", "下午", "傍晚", "晚上") -> hour + 12
            hour != null -> hour
            dayPart == "凌晨" -> 2
            dayPart in listOf("早上", "上午") -> 9
            dayPart == "中午" -> 12
            dayPart == "下午" -> 15
            dayPart == "傍晚" -> 18
            dayPart == "晚上" -> 20
            else -> return null
        }
        if (adjusted !in 0..23 || minute !in 0..59) return null
        val value = current.toLocalDate().plusDays(days).atTime(LocalTime.of(adjusted, minute)).atZone(current.zone)
        return value.takeIf { it.isAfter(current) }
    }

    fun record(
        text: String,
        suppliedTitle: String,
        audioId: String,
        think: Boolean,
        chosen: Kind?,
        attachments: List<DraftAttachment> = emptyList()
    ): JSONObject {
        val url = link(text)
        val kind = chosen ?: when {
            url.isNotEmpty() -> Kind.article
            task.containsMatchIn(text) -> Kind.task
            else -> Kind.idea
        }
        val zone = ZoneId.systemDefault()
        val stamp = now()
        val candidate = if (kind == Kind.task) suggested(text, ZonedDateTime.now(zone)) else null
        val imagesOnly = attachments.isNotEmpty() && attachments.all { it.kind == "image" }
        val fallbackTitle = when {
            audioId.isNotBlank() -> "语音记录"
            imagesOnly -> "图片记录"
            attachments.isNotEmpty() -> attachments.first().filename.take(38)
            else -> "随手记"
        }
        val title = suppliedTitle.trim().ifBlank {
            if (kind == Kind.article && url.isNotEmpty()) {
                text.replace(url, "").trim().lineSequence().firstOrNull { it.isNotBlank() }
                    ?: runCatching { URI(url).host }.getOrNull().orEmpty().ifBlank { "分享的链接" }
            } else {
                text.substringAfter("提醒我", text).trim().lineSequence().firstOrNull()
                    .orEmpty().take(38).ifBlank { fallbackTitle }
            }
        }
        val attArray = JSONArray().apply { attachments.forEach { put(it.encode()) } }
        return json(
            "id" to uuid(), "type" to kind.name, "title" to title, "original_text" to text,
            "body_text" to text, "source_url" to url, "source_type" to when {
                audioId.isNotEmpty() -> "voice"
                url.isNotEmpty() -> source(url)
                imagesOnly -> "image"
                attachments.isNotEmpty() -> "file"
                else -> "text"
            },
            "audio_id" to audioId, "attachments" to attArray, "transcript" to "",
            "timezone" to zone.id, "type_source" to if (chosen != null) "user" else "auto",
            "title_source" to if (suppliedTitle.isNotBlank()) "user" else "auto",
            "captured_at" to stamp, "created_at" to stamp, "updated_at" to stamp,
            "processing_mode" to if (think) "think" else "save",
            "processing_state" to if (kind == Kind.article || think) "queued" else "idle",
            "reminder_state" to if (candidate != null) "proposed" else "unscheduled",
            "proposed_at" to candidate?.toInstant()?.truncatedTo(java.time.temporal.ChronoUnit.SECONDS)?.toString(), "version" to 0
        )
    }
}

fun message(role: String, text: String): JSONObject =
    json("id" to uuid(), "role" to role, "text" to text, "created_at" to now())

fun containsNullCharacter(value: Any?): Boolean = when (value) {
    is String -> '\u0000' in value
    is JSONObject -> value.keys().asSequence().any { containsNullCharacter(value.opt(it)) }
    is JSONArray -> (0 until value.length()).any { containsNullCharacter(value.opt(it)) }
    else -> false
}
