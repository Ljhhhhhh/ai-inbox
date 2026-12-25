package app.shiye.mobile

import android.app.PendingIntent
import android.content.Context
import android.widget.RemoteViews
import androidx.compose.runtime.Composable
import androidx.core.app.NotificationCompat
import org.json.JSONObject

/** 当前安装包用哪套界面。这是在用版本的界面；新界面在 src/sunset 有同名的一份。 */
internal object Edition {
    val captureActivity: Class<*> = CaptureActivity::class.java

    @Composable
    fun App(dark: Boolean, store: Store, network: Network, voice: Voice, quick: QuickCapture, destination: String,
            request: Int, foreground: Boolean) = ShiyeTheme(darkTheme = dark) {
        ShiyeApp(store, network, voice, quick, destination, request, foreground)
    }

    fun widget(context: Context, widthDp: Int, heightDp: Int) =
        RemoteViews(context.packageName, if (isNarrowWidget(widthDp)) R.layout.capture_widget_small else R.layout.capture_widget)

    fun dressReminder(builder: NotificationCompat.Builder, context: Context, record: JSONObject,
                      done: PendingIntent, snooze: PendingIntent) {
        builder.setContentTitle("提醒时间到了")
            .setContentText(record.str("title"))
            .addAction(0, "标为完成", done)
            .addAction(0, "一小时后再提醒", snooze)
    }
}
