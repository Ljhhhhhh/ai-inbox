package app.shiye.mobile

import org.junit.Assert.*
import org.junit.Test
import java.io.File

class OperationLabelTest {
    /** 从 [start]（左括号的位置）取出这次调用的顶层参数。 */
    private fun arguments(source: String, start: Int): List<String> {
        val out = mutableListOf<String>()
        val current = StringBuilder()
        var depth = 0
        var quoted = false
        for (index in start until source.length) {
            val c = source[index]
            if (c == '"' && source[index - 1] != '\\') quoted = !quoted
            if (!quoted) {
                if (c in "([{" && depth++ == 0) continue
                if (c in ")]}" && --depth == 0) return out + current.toString().trim()
                if (c == ',' && depth == 1) {
                    out += current.toString().trim()
                    current.clear()
                    continue
                }
            }
            current.append(c)
        }
        return out
    }

    private fun queuedKinds(): Set<String> {
        // 每种入队写法里，操作种类是第几个参数。
        val calls = mapOf("network.queue(" to 4, "store.action(" to 0, "db.enqueue(" to 0)
        val dir = File("src/main/java/app/shiye/mobile")
        return dir.listFiles { file -> file.extension == "kt" }!!.flatMap { file ->
            val source = file.readText()
            calls.flatMap { (call, position) ->
                Regex(Regex.escape(call)).findAll(source).map { match ->
                    val args = arguments(source, match.range.last)
                    args.getOrNull(position).orEmpty().also { assertTrue("${file.name}: $args", it.isNotBlank()) }
                }.toList()
            }
        }.filter { it.startsWith('"') }.map { it.trim('"') }.toSet()
    }

    @Test fun everyQueuedOperationHasAName() {
        val kinds = queuedKinds()
        assertTrue("没有扫到入队代码：$kinds", kinds.containsAll(listOf("create", "record", "duplicate", "task", "reminder",
            "manual", "processing", "message", "question", "review", "memory", "delivery", "delete", "skill", "skill_exit", "message_retry")))
        assertEquals(emptySet<String>(), kinds - operationLabels.keys)
    }

    @Test fun namesNeverFallBackToTheQueueItself() {
        operationLabels.forEach { (kind, label) ->
            assertTrue(kind, label.isNotBlank() && label != "待传操作")
        }
        assertEquals("新增记录", operationLabel("create"))
        assertEquals("其他改动", operationLabel("from_a_newer_version"))
    }
}
