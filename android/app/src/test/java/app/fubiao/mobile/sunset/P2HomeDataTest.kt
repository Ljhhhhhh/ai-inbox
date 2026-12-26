package app.fubiao.mobile.sunset

import app.fubiao.mobile.Kind
import app.fubiao.mobile.QuickDraft
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.ZoneId
import java.time.ZonedDateTime

class P2HomeDataTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    private val now = ZonedDateTime.of(2026, 12, 23, 12, 0, 0, 0, zone).toInstant()

    @Test fun explicitTypeWinsOverRecognizedTime() {
        val text = "明天下午三点交清单"
        assertEquals(Kind.task, writeKind(QuickDraft(text)))
        assertEquals(Kind.note, writeKind(QuickDraft(text, chosen = Kind.note)))
        assertNull(writeTime(QuickDraft(text, chosen = Kind.note), now))
        assertNull(writeTime(QuickDraft("提醒我明晚给妈妈打电话", chosen = Kind.task), now))
    }
}
