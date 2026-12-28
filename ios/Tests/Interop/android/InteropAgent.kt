package app.fubiao.mobile

import android.util.Base64
import androidx.test.platform.app.InstrumentationRegistry
import app.fubiao.mobile.sunset.TaskChange
import app.fubiao.mobile.sunset.persistTask
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Test
import java.io.File
import java.security.MessageDigest

/**
 * 三端互通脚本的安卓代理：一次插桩跑一步，走应用界面用的那几条写入路径，结果写进应用私有目录。
 * 只由 ios/Tests/Interop 在导出的临时副本里编译，对着隔离服务端用。
 */
class InteropAgent {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    @Test fun step() {
        val encoded = checkNotNull(InstrumentationRegistry.getArguments().getString("req"))
        val request = JSONObject(String(Base64.decode(encoded, Base64.DEFAULT)))
        val store = Store.of(context)
        val network = Network(context)
        val out = JSONObject()
        fun id() = request.getString("id")
        try {
            when (request.getString("op")) {
                "pair" -> runBlocking { network.pair(request.getString("url"), request.getString("code")) }
                "sync" -> out.put("synced", runBlocking { network.sync(manual = true) })
                "complete" -> store.sunsetTransaction { store.persistTask(id(), TaskChange.Complete) }
                "edit" -> store.save(checkNotNull(store.record(id())).put("body_text", request.getString("text")))
                // 和冲突页的两个按钮走同一个入口。
                "resolve" -> store.resolveConflict(id(), request.getBoolean("mine"))
                else -> error("不认识的步骤")
            }
        } catch (error: Throwable) {
            out.put("error", error.javaClass.simpleName + ": " + error.message.orEmpty())
        }
        out.put("records", JSONArray().apply {
            store.records().forEach { record ->
                put(JSONObject()
                    .put("id", record.str("id"))
                    .put("title", record.str("title"))
                    .put("body", record.str("body_text"))
                    .put("type", record.str("type"))
                    .put("done", record.str("reminder_state") == "completed")
                    .put("deleted", record.str("deleted_at").isNotBlank())
                    .put("conflict", store.conflict(record.str("id")) != null)
                    .put("attachments", JSONArray().apply {
                        record.objects("attachments").forEach { attachment ->
                            val id = attachment.str("id")
                            // 摘要按真正拿到手的字节算，不抄记录里写的那个。
                            val file = runCatching { runBlocking { network.downloadAttachment(id) } }.getOrNull()
                            put(JSONObject().put("id", id).put("sha256", file?.let(::digest).orEmpty()))
                        }
                    }))
            }
        })
        out.put("pending", store.pending().size)
        File(context.filesDir, "interop.json").writeText(out.toString())
    }

    private fun digest(file: File) =
        MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) }
}
