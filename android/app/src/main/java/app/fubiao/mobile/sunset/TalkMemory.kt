package app.fubiao.mobile.sunset

import app.fubiao.mobile.str
import app.fubiao.mobile.objects
import org.json.JSONObject

internal fun memoryTargets(editor: JSONObject, key: String, legacy: String): List<String> {
    val list = editor.optJSONArray(key)
        ?: return listOf(editor.str(legacy)).filter(String::isNotBlank)
    return List(list.length()) { list.optString(it) }.filter(String::isNotBlank).distinct()
}

internal fun memoryHashes(targets: List<String>, previews: List<JSONObject>): JSONObject? {
    if (targets.isEmpty()) return null
    val hashes = JSONObject()
    for (target in targets) {
        val preview = previews.firstOrNull { it.str("target") == target } ?: return null
        val hash = preview.str("content_hash")
        if (hash.isBlank() || preview.optJSONObject("error") != null) return null
        hashes.put(target, hash)
    }
    return hashes
}


internal fun validatedMemoryConfirmation(request: JSONObject, latest: JSONObject, targets: List<String>,
                                        text: String, warning: String): JSONObject {
    val submitted = request.optJSONObject("content_hashes")
    val current = memoryHashes(targets, latest.objects("previews"))
    check(warning.isBlank() && latest.str("status") == "draft" && latest.optLong("version") == request.optLong("base_version") &&
        latest.str("text").trim() == text.trim() && submitted != null && current != null &&
        submitted.length() == current.length() && targets.all { submitted.str(it) == current.str(it) }) {
        "预览已变化，请重新核对。"
    }
    return request
}
