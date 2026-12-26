package app.fubiao.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ShareIntakeTest {
    @Test
    fun normalizeSharedText_fallsBackToHtmlAndDataUrl() {
        assertEquals(
            "https://x.com/user/status/123",
            ShareIntake.normalizeSharedText("  https://x.com/user/status/123  ", "<p>ignored</p>", "https://ignored.example")
        )
        assertEquals(
            "文章标题 正文摘录",
            ShareIntake.normalizeSharedText("", "<p>文章标题</p><p>正文摘录</p>", null)
        )
        assertEquals(
            "https://mp.weixin.qq.com/s/abc",
            ShareIntake.normalizeSharedText("", "", "https://mp.weixin.qq.com/s/abc")
        )
        assertEquals("", ShareIntake.normalizeSharedText("", "", "content://media/1"))
    }

    @Test
    fun defaultKind_andSourceBadge_coverSocialPlatformsAndMedia() {
        val xhsShare = "72 【用Codex，值得养成的进度记录习惯 | 小红书】 https://xhslink.cn/o/abc123 复制本条信息打开小红书"
        assertEquals(Kind.article, ShareIntake.defaultKind(xhsShare, hasUris = false))
        assertEquals("小红书", ShareIntake.sourceBadge(xhsShare, uriCount = 0, mimeType = "text/plain"))
        assertEquals("xiaohongshu", Capture.source("https://www.rednote.com/explore/6b004d3300000000260105f4"))

        assertEquals(Kind.article, ShareIntake.defaultKind("https://mp.weixin.qq.com/s/0DP64LpbVBwyEgCTcIvpqg", false))
        assertEquals("公众号", ShareIntake.sourceBadge("https://mp.weixin.qq.com/s/0DP64LpbVBwyEgCTcIvpqg", 0, "text/plain"))

        assertEquals(Kind.article, ShareIntake.defaultKind("https://x.com/ML_Philosophy/status/2132107354107707436", false))
        assertEquals("来自 X", ShareIntake.sourceBadge("https://x.com/ML_Philosophy/status/2132107354107707436", 0, "text/plain"))

        assertEquals(Kind.idea, ShareIntake.defaultKind("随手记录一条灵感", false))
        assertEquals("文字", ShareIntake.sourceBadge("随手记录一条灵感", 0, "text/plain"))
        assertEquals("图片 · 3 项", ShareIntake.sourceBadge("", 3, "image/jpeg"))
        assertEquals("PDF", ShareIntake.sourceBadge("", 1, "application/pdf"))
    }

    @Test
    fun buildRecord_mergesRemarkAndPreservesUrlAndNote() {
        val record = ShareIntake.buildRecord(
            sharedText = "https://x.com/ML_Philosophy/status/2132107354107707436",
            suppliedTitle = "Sun Tzu Notes",
            remark = "周末精读这 10 页图",
            audioId = "",
            think = true,
            kind = Kind.article,
            attachments = emptyList()
        )
        assertEquals("article", record.str("type"))
        assertEquals("x", record.str("source_type"))
        assertEquals("https://x.com/ML_Philosophy/status/2132107354107707436", record.str("source_url"))
        assertEquals("Sun Tzu Notes", record.str("title"))
        assertEquals("周末精读这 10 页图", record.str("note"))
        assertEquals("think", record.str("processing_mode"))
        assertEquals("think", Protocol.create(record, null).str("capture_mode"))
        assertEquals("待提炼", recordState(record))
        assertTrue(record.str("original_text").contains("周末精读这 10 页图"))
    }
}
