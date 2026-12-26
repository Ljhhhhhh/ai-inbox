package app.fubiao.mobile

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SyncWorkerTest {
    @Test
    fun nothingNewRunsSingleRound() = runBlocking {
        var rounds = 0
        val pending = mutableSetOf("a")

        val ok = runSyncUntilSettled(
            pendingIds = { pending.toSet() },
            syncOnce = {
                rounds++
                pending.remove("a")
                true
            }
        )

        assertTrue(ok)
        assertEquals(1, rounds)
    }

    @Test
    fun newIdDuringRoundTriggersSecondRound() = runBlocking {
        var rounds = 0
        val pending = mutableSetOf("a")

        val ok = runSyncUntilSettled(
            pendingIds = { pending.toSet() },
            syncOnce = {
                rounds++
                if (rounds == 1) {
                    pending.remove("a")
                    // 模拟同步途中新入队的写入。
                    pending.add("b")
                } else {
                    pending.remove("b")
                }
                true
            }
        )

        assertTrue(ok)
        assertEquals(2, rounds)
        assertTrue(pending.isEmpty())
    }

    @Test
    fun blockedIdsRemainingDoNotTriggerExtraRound() = runBlocking {
        var rounds = 0
        val pending = mutableSetOf("blocked-1", "conflict-2", "ok-3")

        val ok = runSyncUntilSettled(
            pendingIds = { pending.toSet() },
            syncOnce = {
                rounds++
                pending.remove("ok-3")
                true
            }
        )

        assertTrue(ok)
        assertEquals(1, rounds)
        assertEquals(setOf("blocked-1", "conflict-2"), pending)
    }

    @Test
    fun failedRoundStopsImmediatelyAndReturnsFalse() = runBlocking {
        var rounds = 0
        val pending = mutableSetOf("a")

        val ok = runSyncUntilSettled(
            pendingIds = { pending.toSet() },
            syncOnce = {
                rounds++
                pending.add("b")
                false
            }
        )

        assertFalse(ok)
        assertEquals(1, rounds)
    }

    @Test
    fun alwaysNewIdsStopsAfterFiveRounds() = runBlocking {
        var rounds = 0
        val pending = mutableSetOf("op-0")

        val ok = runSyncUntilSettled(
            pendingIds = { pending.toSet() },
            syncOnce = {
                rounds++
                pending.clear()
                pending.add("op-$rounds")
                true
            }
        )

        assertTrue(ok)
        assertEquals(MAX_SYNC_ROUNDS, rounds)
        assertEquals(5, rounds)
    }

    @Test
    fun stoppedWorkerDoesNotRunExtraRound() = runBlocking {
        var rounds = 0
        var stopped = false
        val pending = mutableSetOf<String>()

        val ok = runSyncUntilSettled(
            pendingIds = { pending.toSet() },
            syncOnce = {
                rounds++
                pending.add("new-after-stop")
                stopped = true
                true
            },
            isStopped = { stopped }
        )

        assertTrue(ok)
        assertEquals(1, rounds)
    }

    @Test
    fun cancellationPropagates() {
        var thrown: CancellationException? = null
        try {
            runBlocking {
                runSyncUntilSettled(
                    pendingIds = { emptySet() },
                    syncOnce = { throw CancellationException("cancelled during sync") }
                )
            }
        } catch (e: CancellationException) {
            thrown = e
        }
        assertEquals("cancelled during sync", thrown?.message)

        var preCancelled: CancellationException? = null
        var rounds = 0
        try {
            runBlocking {
                cancel("cancelled before sync")
                runSyncUntilSettled(
                    pendingIds = { emptySet() },
                    syncOnce = {
                        rounds++
                        true
                    }
                )
            }
        } catch (e: CancellationException) {
            preCancelled = e
        }
        assertEquals(0, rounds)
        assertEquals("cancelled before sync", preCancelled?.message)
    }
}
