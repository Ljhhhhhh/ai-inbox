package app.fubiao.mobile.sunset

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 工具行和回话条占用高度的预算。 */
class TideFrameTest {
    @Test fun toolHeaderAndDockLeavePlentyOfReadingSpace() {
        val screen = 754f
        assertTrue(screen - 36f - TideTopBarDp - 58f >= screen * .80f)
        assertTrue(screen - 36f - TideTopBarDp - 58f - 280f >= screen * .40f)
    }

    /** 347×754 dp、状态栏 36 dp：详情页常驻回话条阅读途中 >= 80%，键盘弹出 >= 45%。 */
    @Test fun contentKeepsItsShareOfA347By754Screen() {
        val height = 754f
        val status = 36f
        val replyBarHeight = 66f
        val reading = height - status - replyBarHeight
        assertTrue("reading ratio ${reading / height}", reading / height >= .80f)
        val keyboard = height - status - 280f - replyBarHeight
        assertTrue("keyboard ratio ${keyboard / height}", keyboard / height >= .45f)
    }

    /** 24 sp 正好两行、27 sp 要三行的标题仍用 24 sp；24 sp 放不下两行才降到 21 sp。 */
    @Test fun titleDropsTo21OnlyWhenItNeedsAThirdLineAt24() {
        assertEquals(24f, titleSize { size -> if (size >= 27f) 3 else 2 }, 0f)
        assertEquals(21f, titleSize { size -> if (size >= 24f) 3 else 2 }, 0f)
    }

    /** 选时页切到不显式调 TideBars 的页面（文章、编辑等）时，系统栏按当前页回退主题色，不被退出中的页面覆盖。 */
    @Test fun tideBarsHostIsolatesRoutesDuringTransitionsAndDefaultsCleanly() {
        val host = TideBarsHost()
        val timeToken = Any()
        val homeToken = Any()

        // 夜间主题下选时页白天/浅色天空声明 darkStatus = false
        host.set("time:1", timeToken, TideBarSpec(darkStatus = false, darkNavigation = true))
        assertEquals(TideBarSpec(false, true), host.resolve("time:1", defaultDark = true))

        // 切到文章页（未调用 TideBars），即使选时页尚未退出仍写新值，文章页也立刻回到夜间主题浅色图标
        host.set("time:1", timeToken, TideBarSpec(darkStatus = false, darkNavigation = true))
        assertEquals(TideBarSpec(true, true), host.resolve("detail:2", defaultDark = true))

        // 日间主题下选时页深夜声明 darkStatus = true，返回文章页立刻恢复深色图标
        host.set("time:1", timeToken, TideBarSpec(darkStatus = true, darkNavigation = false))
        assertEquals(TideBarSpec(true, false), host.resolve("time:1", defaultDark = false))
        assertEquals(TideBarSpec(false, false), host.resolve("detail:2", defaultDark = false))

        // 预测返回预览首页时，首页写入自己的槽位不抢占当前选时页；提交返回后立即生效
        host.set(barRouteKey(AppState.Library), homeToken, TideBarSpec(darkStatus = false, darkNavigation = false))
        assertEquals(TideBarSpec(true, false), host.resolve("time:1", defaultDark = false))
        assertEquals(TideBarSpec(false, false), host.resolve(barRouteKey(AppState.Home), defaultDark = false))

        // 选时页退出清理后，原槽位回退到主题默认
        host.clear("time:1", timeToken)
        assertEquals(TideBarSpec(true, true), host.resolve("time:1", defaultDark = true))
    }

}
