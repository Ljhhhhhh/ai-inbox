package app.shiye.mobile

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.file.Files

class AppUpdaterTest {
    private val validSha = "a".repeat(64)

    @Test
    fun parseManifest_acceptsValidHttpsManifest() {
        val raw = """
            {
              "version_code": 3,
              "version_name": "1.2.0",
              "apk_url": "https://inbox.plusdoit.com/android/shiye-1.2.0-3.apk",
              "sha256": "${"A".repeat(64)}",
              "byte_size": 12345678,
              "release_notes": "修复若干问题\n优化更新体验",
              "published_at": "2026-12-21T12:00:00Z",
              "min_supported_version_code": 1
            }
        """.trimIndent()

        val manifest = parseUpdateManifest(raw, "https://inbox.plusdoit.com/android/latest.json")
        assertEquals(3L, manifest.versionCode)
        assertEquals("1.2.0", manifest.versionName)
        assertEquals("https://inbox.plusdoit.com/android/shiye-1.2.0-3.apk", manifest.apkUrl)
        assertEquals(validSha, manifest.sha256)
        assertEquals(12345678L, manifest.byteSize)
        assertTrue(isUpdateAvailable(2L, manifest))
        assertFalse(isUpdateAvailable(3L, manifest))
        assertFalse(isUpdateAvailable(4L, manifest))
    }

    @Test(expected = IllegalArgumentException::class)
    fun parseManifest_rejectsCleartextApkForHttpsManifest() {
        val raw = """
            {
              "version_code": 3,
              "version_name": "1.2.0",
              "apk_url": "http://inbox.plusdoit.com/android/shiye-1.2.0-3.apk",
              "sha256": "$validSha",
              "byte_size": 1000
            }
        """.trimIndent()
        parseUpdateManifest(raw, "https://inbox.plusdoit.com/android/latest.json")
    }

    @Test(expected = IllegalArgumentException::class)
    fun parseManifest_rejectsInvalidSha256() {
        val raw = """
            {
              "version_code": 3,
              "version_name": "1.2.0",
              "apk_url": "https://inbox.plusdoit.com/android/shiye-1.2.0-3.apk",
              "sha256": "not-a-sha",
              "byte_size": 1000
            }
        """.trimIndent()
        parseUpdateManifest(raw, "https://inbox.plusdoit.com/android/latest.json")
    }

    @Test(expected = IllegalArgumentException::class)
    fun parseManifest_rejectsOversizedByteSize() {
        val raw = """
            {
              "version_code": 3,
              "version_name": "1.2.0",
              "apk_url": "https://inbox.plusdoit.com/android/shiye-1.2.0-3.apk",
              "sha256": "$validSha",
              "byte_size": ${MAX_UPDATE_APK_BYTES + 1L}
            }
        """.trimIndent()
        parseUpdateManifest(raw, "https://inbox.plusdoit.com/android/latest.json")
    }

    @Test
    fun verifyApkFile_checksSha256AndLength() {
        val tmp = Files.createTempFile("shiye-update-test-", ".apk").toFile()
        try {
            tmp.writeBytes("hello-shiye-apk".toByteArray())
            val digest = computeFileSha256(tmp)
            assertEquals(64, digest.length)
            assertTrue(verifyApkFile(tmp, digest, tmp.length()))
            assertFalse(verifyApkFile(tmp, "b".repeat(64), tmp.length()))
            assertFalse(verifyApkFile(tmp, digest, tmp.length() + 1L))
        } finally {
            tmp.delete()
        }
    }

    @Test
    fun formatByteSize_formatsHumanReadableUnits() {
        assertEquals("512 B", formatByteSize(512L))
        assertEquals("2 KB", formatByteSize(2048L))
        assertEquals("11.5 MB", formatByteSize((11.5 * 1024 * 1024).toLong()))
    }

    @Test
    fun friendlyUpdateError_hidesRawEnglishHostErrors() {
        val offlineMsg = friendlyUpdateError(
            java.net.UnknownHostException("Unable to resolve host \"inbox.plusdoit.com\""),
            "1.2.1"
        )
        assertTrue(offlineMsg.contains("当前离线"))
        assertTrue(offlineMsg.contains("v1.2.1"))
        assertFalse(offlineMsg.contains("Unable to resolve"))

        val timeoutMsg = friendlyUpdateError(java.net.SocketTimeoutException("timeout"), "1.2.1")
        assertTrue(timeoutMsg.contains("超时"))
    }

    @Test
    fun checkForUpdate_parsesMockHttpsResponse() {
        val payload = """
            {
              "version_code": 5,
              "version_name": "1.5.0",
              "apk_url": "https://inbox.plusdoit.com/android/shiye-1.5.0-5.apk",
              "sha256": "$validSha",
              "byte_size": 4096,
              "release_notes": "测试版本"
            }
        """.trimIndent()
        val mockClient = OkHttpClient.Builder()
            .addInterceptor { chain ->
                Response.Builder()
                    .request(chain.request())
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("OK")
                    .body(payload.toResponseBody("application/json".toMediaType()))
                    .build()
            }
            .build()
        val url = "https://inbox.plusdoit.com/android/latest.json"
        val available = AppUpdater.checkForUpdate(url, currentVersionCode = 2L, client = mockClient)
        assertTrue(available is UpdateCheckResult.Available)
        assertEquals(5L, (available as UpdateCheckResult.Available).manifest.versionCode)

        val upToDate = AppUpdater.checkForUpdate(url, currentVersionCode = 5L, client = mockClient)
        assertTrue(upToDate is UpdateCheckResult.UpToDate)
    }
}
