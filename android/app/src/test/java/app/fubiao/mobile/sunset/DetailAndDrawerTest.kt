package app.fubiao.mobile.sunset

import androidx.activity.BackEventCompat
import app.fubiao.mobile.Kind
import app.fubiao.mobile.json
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DetailAndDrawerTest {

    // 1. 回话条按钮状态与提示字
    @Test fun replyBarButtonFollowsState() {
        fun of(content: Boolean = false, voice: Boolean = true, working: Boolean = false, replying: Boolean = false, stop: Boolean = false) =
            replyAction(content, voice, working, replying, stop)
        assertEquals(ReplyAction.Speak, of())
        assertEquals(ReplyAction.None, of(voice = false))
        assertEquals(ReplyAction.Send, of(content = true))
        assertEquals(ReplyAction.Send, of(content = true, voice = false))
        // 在答：叫得停才给停止；叫不停时不管写没写都只能等。
        assertEquals(ReplyAction.Stop, of(replying = true, stop = true))
        assertEquals(ReplyAction.Stop, of(content = true, replying = true, stop = true))
        assertEquals(ReplyAction.Wait, of(replying = true))
        assertEquals(ReplyAction.Wait, of(content = true, replying = true))
        // 本机正在存或发，优先于其他状态。
        assertEquals(ReplyAction.Working, of(content = true, working = true, replying = true, stop = true))
        // 上一句答完后残留的 canStop 不能露出停止。
        assertEquals(ReplyAction.Speak, of(stop = true))
    }

    @Test fun replyBarHintTellsWhatIsPossibleNow() {
        assertEquals("写一句，或按住说话", replyBarHint("写一句", replying = false, canHold = true))
        assertEquals("写一句", replyBarHint("写一句", replying = false, canHold = false))
        assertEquals("可以先写下一句", replyBarHint("写一句", replying = true, canHold = false))
    }

    @Test fun replyBarHintsMatchPageKinds() {
        assertEquals("问问这一页", replyHint(Kind.article, inTalk = false, hasPendingQuestion = false))
        assertEquals("问问这一页", replyHint(Kind.task, inTalk = false, hasPendingQuestion = false))
        assertEquals("接着想", replyHint(Kind.idea, inTalk = false, hasPendingQuestion = false))
        assertEquals("接着想", replyHint(Kind.note, inTalk = false, hasPendingQuestion = false))
        assertEquals("写一句", replyHint(Kind.idea, inTalk = true, hasPendingQuestion = false))
        assertEquals("回答这个问题", replyHint(Kind.idea, inTalk = true, hasPendingQuestion = true))
    }

    // 3. 更多面板按记录类型与上下文列出的项目
    @Test fun moreSheetListsArticleActions() {
        val unreadArticle = json(
            "id" to "a1", "type" to "article", "title" to "测试文章",
            "summary" to "提炼", "coverage" to "full", "extraction_state" to "succeeded", "read" to false,
        )
        val spec = buildMoreSpec(
            record = unreadArticle,
            inTalk = false,
            paired = true,
            hasConversation = true,
            transcribeQueued = false,
            canShare = true,
        )
        assertEquals(listOf(MoreActionId.Archive, MoreActionId.Bookmark, MoreActionId.Share, MoreActionId.Edit), spec.topRow)
        assertEquals(listOf(MoreActionId.Memory, MoreActionId.MarkRead, MoreActionId.ViewTalk), spec.listItems)
        assertEquals(MoreActionId.Delete, spec.destructive)

        // 已读且无可分享内容：不列分享，切换为标为未读
        val readPrivate = unreadArticle.put("read", true)
        val spec2 = buildMoreSpec(
            record = readPrivate,
            inTalk = false,
            paired = true,
            hasConversation = false,
            transcribeQueued = false,
            canShare = false,
        )
        assertEquals(listOf(MoreActionId.Archive, MoreActionId.Bookmark, MoreActionId.Edit), spec2.topRow)
        assertEquals(listOf(MoreActionId.Memory, MoreActionId.MarkUnread), spec2.listItems)
    }

    @Test fun moreSheetListsTaskAndVoiceAndTalkActions() {
        val openTask = json("id" to "t1", "type" to "task", "title" to "交清单", "reminder_state" to "scheduled")
        val openSpec = buildMoreSpec(openTask, inTalk = false, paired = true, hasConversation = false, transcribeQueued = false, canShare = true)
        assertTrue(MoreActionId.CancelTask in openSpec.listItems)

        val doneTask = json("id" to "t2", "type" to "task", "title" to "交清单", "reminder_state" to "completed")
        val doneSpec = buildMoreSpec(doneTask, inTalk = false, paired = true, hasConversation = false, transcribeQueued = false, canShare = true)
        assertFalse(MoreActionId.CancelTask in doneSpec.listItems)

        val failedVoice = json("id" to "n1", "type" to "note", "audio_id" to "au1", "transcript_state" to "failed")
        val voiceSpec = buildMoreSpec(failedVoice, inTalk = false, paired = true, hasConversation = false, transcribeQueued = false, canShare = false)
        assertTrue(MoreActionId.RetryTranscribe in voiceSpec.listItems)
        assertFalse(MoreActionId.Share in voiceSpec.topRow)

        val idea = json("id" to "i1", "type" to "idea", "title" to "点子", "skill" to "grill_me")
        val talkSpec = buildMoreSpec(
            record = idea, inTalk = true, paired = true, hasConversation = true, transcribeQueued = false, canShare = true,
            talkBusy = false, hasConclusion = false, talkMessageCount = 3, hasSkill = true,
        )
        assertFalse(MoreActionId.ViewTalk in talkSpec.listItems)
        assertTrue(MoreActionId.MakeConclusion in talkSpec.listItems)
        assertTrue(MoreActionId.ExitSkill in talkSpec.listItems)
        assertFalse(MoreActionId.ToggleHistory in talkSpec.listItems)

        val conclusionSpec = buildMoreSpec(
            record = idea, inTalk = true, paired = true, hasConversation = true, transcribeQueued = false, canShare = true,
            talkBusy = false, hasConclusion = true, talkMessageCount = 4, hasSkill = false,
        )
        assertFalse(MoreActionId.MakeConclusion in conclusionSpec.listItems)
        assertTrue(MoreActionId.ToggleHistory in conclusionSpec.listItems)
        assertFalse(MoreActionId.ExitSkill in conclusionSpec.listItems)
    }

    // 3. 手势方向与跟手纯逻辑：预测返回方向、上滑取消录音跟手距离
    @Test fun predictiveBackExitSignFollowsSwipeEdge() {
        assertEquals(1, backExitSign(BackEventCompat.EDGE_LEFT))
        assertEquals(-1, backExitSign(BackEventCompat.EDGE_RIGHT))
        assertEquals(1, backExitSign(null))
    }

    @Test fun cancelPullTracksUpwardOnlyAndNeverSinksBelowZero() {
        assertEquals(0f, cancelPullDp(0f, 3f), 0.001f)
        assertEquals(0f, cancelPullDp(-50f, 3f), 0.001f)
        val half = cancelPullDp(CancelDistance * 0.5f * 3f, 3f)
        assertEquals(12f, half, 0.01f)
        val atThreshold = cancelPullDp(CancelDistance * 3f, 3f)
        assertEquals(24f, atThreshold, 0.01f)
        val beyond = cancelPullDp(CancelDistance * 3f * 3f, 3f)
        assertTrue(beyond > 24f && beyond <= 32f)
    }

    // 5. 共用草稿中心（TalkDraftHub）：切页立即可见、未编辑页不覆写、发送中离页不写回、撤回同步不被覆盖
    @Test fun sharedDraftImmediateSwitchDoesNotLoseText() = runBlocking {
        val persisted = mutableMapOf<String, String>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val hub = TalkDraftHub(
                load = { TalkDraft("旧草稿") },
                persist = { id, encoded -> persisted[id] = encoded; true },
                scope = scope,
                debounceMs = 230L,
            )
            // 页面 A 在 230ms 防抖未落盘前输入，立刻切到页面 B
            val pageA = hub.entry("item1")
            hub.edit("item1", pageA.draft.revised(text = "刚输入的新字"))
            val pageB = hub.entry("item1")
            assertEquals("刚输入的新字", pageB.draft.text)

            // 页面 A 离页刷盘，页面 B 未编辑即离页（pageEdited = false）
            hub.flushIfDirty("item1", pageEdited = true)
            val savedAfterA = persisted["item1"]
            assertTrue(savedAfterA != null && JSONObject(savedAfterA).optString("text") == "刚输入的新字")

            hub.flushIfDirty("item1", pageEdited = false)
            assertEquals("刚输入的新字", hub.entry("item1").draft.text)
            assertEquals(savedAfterA, persisted["item1"])
        } finally {
            scope.cancel()
        }
    }

    @Test fun sharedDraftUntouchedPageNeverOverwritesOtherPageOrWithdraw() = runBlocking {
        var persistCalls = 0
        val persisted = mutableMapOf<String, String>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val hub = TalkDraftHub(
                load = { TalkDraft("初始") },
                persist = { id, encoded -> persistCalls++; persisted[id] = encoded; true },
                scope = scope,
                debounceMs = 0L,
            )
            // 页面 B 先打开但没编辑；随后 withdrawTalk 直接更新了草稿
            hub.entry("item2")
            hub.syncFromStore("item2", TalkDraft("撤回找回的句子"))
            assertEquals(0, persistCalls)
            // 页面 B 未编辑离页：绝不能写回旧草稿
            hub.flushIfDirty("item2", pageEdited = false)
            assertEquals(0, persistCalls)
            assertEquals("撤回找回的句子", hub.entry("item2").draft.text)
        } finally {
            scope.cancel()
        }
    }

    @Test fun sharedDraftLeavingDuringSendNeverWritesSentTextBack() = runBlocking {
        val persisted = mutableMapOf<String, String>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val hub = TalkDraftHub(
                load = { TalkDraft() },
                persist = { id, encoded -> persisted[id] = encoded; true },
                scope = scope,
                debounceMs = 0L,
            )
            hub.edit("item3", TalkDraft("要发出去的话"), immediately = true)
            val gate = CompletableDeferred<Unit>()
            val sendJob = scope.launch {
                hub.send("item3") {
                    gate.await()
                    persisted["item3"] = "" // 模拟 sendTalkDraft 事务清空本机草稿
                    Result.success(Unit)
                }
            }
            assertTrue(hub.entry("item3").sending)
            // 发送中离页（即使该页曾编辑过）：绝不能把已发文字写回
            hub.flushIfDirty("item3", pageEdited = true)
            gate.complete(Unit)
            sendJob.join()

            assertFalse(hub.entry("item3").sending)
            assertEquals("", hub.entry("item3").draft.text)
            assertEquals("", persisted["item3"])

            // 发送失败保留文字与错误信息
            hub.edit("item3", TalkDraft("失败后要留住"), immediately = true)
            val failed = hub.send("item3") { Result.failure(IllegalStateException("写入失败")) }
            assertTrue(failed.isFailure)
            assertEquals("失败后要留住", hub.entry("item3").draft.text)
            assertEquals("写入失败", hub.entry("item3").error)
        } finally {
            scope.cancel()
        }
    }
}
