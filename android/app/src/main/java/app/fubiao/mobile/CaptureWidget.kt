package app.fubiao.mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews

/** 快速收下的 Intent 带上它，表示是从桌面小组件进来的。 */
internal const val EXTRA_FROM_WIDGET = "from_widget"

/** 小组件交给快速收下的动作。 */
internal object CaptureAction {
    const val TEXT = "app.fubiao.mobile.CAPTURE_TEXT"
    const val VOICE = "app.fubiao.mobile.CAPTURE_VOICE"
}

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
        views.setOnClickPendingIntent(R.id.widget_text, openCapture(context, CaptureAction.TEXT))
        views.setOnClickPendingIntent(R.id.widget_voice, openCapture(context, CaptureAction.VOICE))
        manager.updateAppWidget(id, views)
    }
}

/** 1×1 小组件只有一个入口，整张卡都能点。 */
abstract class SingleCaptureWidget(private val layout: Int, private val action: String) : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        ids.forEach { render(context, manager, it) }
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        render(context, manager, id)
    }

    private fun render(context: Context, manager: AppWidgetManager, id: Int) {
        val views = RemoteViews(context.packageName, layout)
        views.setViewVisibility(R.id.widget_back, View.VISIBLE)
        views.setViewVisibility(R.id.widget_saved, View.GONE)
        views.setOnClickPendingIntent(android.R.id.background, openCapture(context, action, id))
        manager.updateAppWidget(id, views)
    }
}

class TextCaptureWidget : SingleCaptureWidget(R.layout.capture_widget_text, CaptureAction.TEXT)
class VoiceCaptureWidget : SingleCaptureWidget(R.layout.capture_widget_voice, CaptureAction.VOICE)

private fun openCapture(
    context: Context,
    action: String,
    widgetId: Int = AppWidgetManager.INVALID_APPWIDGET_ID,
): PendingIntent {
    val intent = Intent(context, Edition.captureActivity)
        .setAction(action)
        .putExtra(EXTRA_FROM_WIDGET, true)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
    if (widgetId != AppWidgetManager.INVALID_APPWIDGET_ID) {
        // extras 不参与 PendingIntent 的匹配，每个实例用自己的 URI。
        intent.data = Uri.parse("fubiao://capture-widget/$widgetId")
        intent.putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)
    }
    // 原有小组件在下次刷新前仍可使用桌面缓存的入口。
    val request = if (action == CaptureAction.VOICE) 1 else 0
    return PendingIntent.getActivity(
        context, request, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}
