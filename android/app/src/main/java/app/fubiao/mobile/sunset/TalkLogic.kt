package app.fubiao.mobile.sunset

import app.fubiao.mobile.objects
import app.fubiao.mobile.str
import org.json.JSONObject

/** 「先不答」和「换个问法」替用户发出去的话。服务端按普通回答处理，界面上不当成用户的原话。 */
internal const val PassAsk = "先跳过这个问题，请问下一个。"
internal const val RephraseAsk = "请换个问法，还是问这个问题。"

/** 对话里的一条。[note] 是这一问后来怎么了，空着表示照常。 */
internal data class TalkLine(val row: JSONObject, val note: String = "")

/** 按钮替用户说的话收进上一问的说明里，不单独占一条。前面没有浮标的话可以挂时，原样留着。 */
internal fun talkLines(rows: List<JSONObject>): List<TalkLine> = buildList {
    rows.forEach { row ->
        val note = when {
            row.str("role") != "user" || row.objects("attachments").isNotEmpty() -> ""
            row.str("text") == PassAsk -> "这题没答，换了一题"
            row.str("text") == RephraseAsk -> "这题没答，换了个问法"
            else -> ""
        }
        val asked = lastOrNull()?.takeIf { it.row.str("role") == "assistant" && it.note.isEmpty() }
        if (note.isNotEmpty() && asked != null) set(lastIndex, asked.copy(note = note))
        else add(TalkLine(row))
    }
}

/** 追问由服务端拼成「承接的话，换行，问题」。拆开后问题可以单独突出；没有承接的话时第一项为空。 */
internal fun splitAsk(text: String): Pair<String, String> {
    val lines = text.lines().map(String::trim).filter(String::isNotBlank)
    val ask = lines.lastOrNull().orEmpty()
    if (lines.size < 2 || !(ask.endsWith('？') || ask.endsWith('?'))) return "" to text.trim()
    return lines.dropLast(1).joinToString("\n") to ask
}

/** 主动思考的几段：小标题和内容。不是这种回答时为空，按普通文字显示。 */
internal fun thinkParts(row: JSONObject): List<Pair<String, String>> {
    val details = row.optJSONObject("structured") ?: return emptyList()
    if (details.str("hypothesis").isBlank() || details.str("constraint").isBlank()) return emptyList()
    return listOf("价值假设" to "hypothesis", "可行性约束" to "constraint", "想问你" to "question")
        .map { (label, key) -> label to details.str(key) }.filter { it.second.isNotBlank() }
}
