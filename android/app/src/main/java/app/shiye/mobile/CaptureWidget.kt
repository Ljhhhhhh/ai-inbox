package app.shiye.mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.os.Bundle

/** 窄于这个宽度按 2×1 排版。 */
internal fun isNarrowWidget(minWidthDp: Int) = minWidthDp in 1 until 220

/** 桌面快速记录小组件。只放两个入口，不读取也不展示任何记录。 */
class CaptureWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        ids.forEach { render(context, manager, it) }
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        render(context, manager, id)
    }

    private fun render(context: Context, manager: AppWidgetManager, id: Int) {
        val options = manager.getAppWidgetOptions(id)
        val views = Edition.widget(context, options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH),
            options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT))
        views.setOnClickPendingIntent(R.id.widget_text, open(context, CaptureActivity.TEXT, 0))
        views.setOnClickPendingIntent(R.id.widget_voice, open(context, CaptureActivity.VOICE, 1))
        manager.updateAppWidget(id, views)
    }

    private fun open(context: Context, action: String, request: Int): PendingIntent = PendingIntent.getActivity(
        context, request,
        Intent(context, Edition.captureActivity)
            .setAction(action)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    )
}
