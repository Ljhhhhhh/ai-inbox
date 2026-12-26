package app.fubiao.mobile.sunset

import app.fubiao.mobile.copy
import app.fubiao.mobile.json
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class I1PlaybackAndReadStateTest {
    private class FakeEngine(
        private val preparedDurationMs: Long = 8_000L,
        private val failMessage: String? = null,
    ) : PlaybackEngine {
        var released = false
        var started = false
        var paused = false
        var posMs = 0L
        private var completeCb: (() -> Unit)? = null
        private var errorCb: ((String) -> Unit)? = null

        override val isPlaying: Boolean get() = started && !paused && !released
        override val currentPositionMs: Long get() = posMs
        override val durationMs: Long get() = preparedDurationMs

        override fun prepare(file: File, onCompleted: () -> Unit, onError: (String) -> Unit): Long {
            failMessage?.let { throw IllegalStateException(it) }
            completeCb = onCompleted
            errorCb = onError
            return preparedDurationMs
        }

        override fun start() {
            started = true
            paused = false
        }

        override fun pause() {
            paused = true
        }

        override fun release() {
            released = true
            started = false
        }

        fun fireComplete() {
            completeCb?.invoke()
        }
    }

    private fun awaitCondition(timeoutMs: Long = 1000L, check: () -> Boolean) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (check()) return
            Thread.sleep(10L)
        }
        assertTrue("条件未在 ${timeoutMs}ms 内满足", check())
    }

    @Test fun playbackTransitionsPlayPauseResumeFinishAndUnavailable() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        val engines = mutableListOf<FakeEngine>()
        val player = RecordingPlayer(
            scope = scope,
            engineFactory = { FakeEngine(8_000L).also(engines::add) },
            ioDispatcher = Dispatchers.Unconfined,
            pollIntervalMs = 20L,
        )
        val dummyFile = File("fake-voice.m4a")
        try {
            assertEquals(PlaybackStatus.Idle, player.stateFor("a1", 8_000L).status)

            player.toggle("a1", 8_000L) { dummyFile }
            awaitCondition { player.state.status == PlaybackStatus.Playing }
            val engine = engines.single()
            engine.posMs = 3_000L
            awaitCondition { player.state.positionMs == 3_000L }
            assertEquals(3_000f / 8_000f, player.state.progress, 0.01f)

            // 暂停保留真实进度
            player.toggle("a1", 8_000L) { dummyFile }
            assertEquals(PlaybackStatus.Paused, player.state.status)
            assertEquals(3_000L, player.state.positionMs)

            // 继续播放
            player.toggle("a1", 8_000L) { dummyFile }
            assertEquals(PlaybackStatus.Playing, player.state.status)

            // 播完回到 Finished 并释放底层引擎
            engine.fireComplete()
            awaitCondition { player.state.status == PlaybackStatus.Finished }
            assertEquals(1f, player.state.progress, 0.001f)
            assertTrue(engine.released)

            // 不可用文件报错但不伪造进度
            player.play("missing", 5_000L) { error("这段录音不在手机上，连上网再听。") }
            awaitCondition { player.state.status == PlaybackStatus.Unavailable }
            assertEquals(0f, player.state.progress, 0.001f)
            assertTrue(player.state.error.contains("连上网再听"))
        } finally {
            player.release()
            scope.cancel()
        }
    }

    @Test fun onlyOneRecordingPlaysAtATimeAndStopsOnRecordingOrLeave() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        val enginesA = mutableListOf<FakeEngine>()
        val enginesB = mutableListOf<FakeEngine>()
        val playerA = RecordingPlayer(scope, { FakeEngine(6_000L).also(enginesA::add) }, Dispatchers.Unconfined, 50L)
        val playerB = RecordingPlayer(scope, { FakeEngine(4_000L).also(enginesB::add) }, Dispatchers.Unconfined, 50L)
        val dummyFile = File("fake-voice.m4a")
        try {
            playerA.play("rec-1", 6_000L) { dummyFile }
            awaitCondition { playerA.state.status == PlaybackStatus.Playing }

            // 另一个播放器开播时自动停掉前一个
            playerB.play("rec-2", 4_000L) { dummyFile }
            awaitCondition { playerB.state.status == PlaybackStatus.Playing }
            assertEquals(PlaybackStatus.Idle, playerA.state.status)
            assertTrue(enginesA.single().released)

            // 开始录音立刻停止当前回听
            playerB.onRecordingStateChanged(true)
            assertEquals(PlaybackStatus.Idle, playerB.state.status)
            assertTrue(enginesB.single().released)
        } finally {
            playerA.release()
            playerB.release()
            scope.cancel()
        }
    }

    @Test fun playbackLabelsCoverAllTalkBackStates() {
        assertEquals("播放录音", playbackActionLabel(PlaybackStatus.Idle))
        assertEquals("正在读取录音", playbackActionLabel(PlaybackStatus.Loading))
        assertEquals("暂停播放录音", playbackActionLabel(PlaybackStatus.Playing))
        assertEquals("继续播放录音", playbackActionLabel(PlaybackStatus.Paused))
        assertEquals("重新播放录音", playbackActionLabel(PlaybackStatus.Finished))
        assertEquals("重试播放录音", playbackActionLabel(PlaybackStatus.Unavailable))

        val playing = PlaybackState("a1", PlaybackStatus.Playing, 4_000L, 12_000L)
        assertTrue(playbackStateDescription(playing).contains("0:04"))
        assertTrue(playbackStateDescription(playing).contains("0:12"))
        assertEquals("0:04 / 0:12", fullPlaybackTimeText(playing))
        assertEquals("上周三说的，0:12", compactPlaybackText(PlaybackState("a1", PlaybackStatus.Idle, 0L, 12_000L), "上周三说的"))
    }

    @Test fun readVisitGatePreventsAutoMarkReadAfterMarkingUnreadInSameVisit() {
        val unreadArticle = json(
            "id" to "art-read-1",
            "type" to "article",
            "summary" to "提炼内容",
            "coverage" to "full",
            "read" to false,
            "archived" to false,
            "deleted_at" to "",
        )
        val readArticle = unreadArticle.copy().put("read", true)

        assertTrue(canToggleReadState(unreadArticle))
        assertFalse(canMarkUnread(unreadArticle))
        assertTrue(canMarkUnread(readArticle))

        // 正常打开未读文章：满足条件时允许自动标已读
        val visit1 = ReadVisitGate("art-read-1")
        assertTrue(visit1.shouldAutoMarkRead(unreadArticle, readingReady = true, contentVisible = true, isCurrentRoute = true))
        assertFalse(visit1.shouldAutoMarkRead(unreadArticle, readingReady = false, contentVisible = true, isCurrentRoute = true))
        assertFalse(visit1.shouldAutoMarkRead(unreadArticle, readingReady = true, contentVisible = false, isCurrentRoute = true))
        assertFalse(visit1.shouldAutoMarkRead(unreadArticle, readingReady = true, contentVisible = true, isCurrentRoute = false))
        assertFalse(visit1.shouldAutoMarkRead(readArticle, readingReady = true, contentVisible = true, isCurrentRoute = true))

        // 同一次访问里点「标为未读」后，停留多久都不再自动标回已读
        visit1.suppressAutoRead()
        assertTrue(visit1.isSuppressed())
        assertFalse(visit1.shouldAutoMarkRead(unreadArticle, readingReady = true, contentVisible = true, isCurrentRoute = true))

        // 离开后重新进入（新的访问实例）：允许再次正常自动标已读
        val visit2 = ReadVisitGate("art-read-1")
        assertTrue(visit2.shouldAutoMarkRead(unreadArticle, readingReady = true, contentVisible = true, isCurrentRoute = true))

        // 非文章、归档或已删除不可标已读/未读
        val idea = json("id" to "idea-1", "type" to "idea", "read" to false)
        assertFalse(canToggleReadState(idea))
        assertFalse(canToggleReadState(unreadArticle.copy().put("archived", true)))
        assertFalse(canToggleReadState(unreadArticle.copy().put("deleted_at", "2026-12-24T00:00:00Z")))
    }
}
