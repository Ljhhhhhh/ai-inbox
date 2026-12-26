package app.fubiao.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import org.json.JSONObject

internal fun Store.conversationMessages(id: String): List<JSONObject> {
    val remote = readPrefix("message:$id:")
    val seen = remote.mapTo(hashSetOf()) { it.str("id") }
    return remote + readPrefix("local_message:$id:").filter { it.str("id") !in seen }
}
