package app.fubiao.mobile

import android.content.Context
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*

/**
 * 「还可以试试」三步卡片的状态，存在本机。只有全新安装、看到过欢迎页、并在本机收下第一条的人才会看到；
 * 关闭或三步都完成后永不再现。
 */
internal object Starter {
    const val Key = "starter_steps"
    const val Shared = "starter_shared"
    const val Welcomed = "welcomed"
    const val Active = "active"
    const val Closed = "closed"

    /** 打开应用时判断一次；已经有结论的不再改。 */
    fun opened(saved: String, freshInstall: Boolean, hasRecords: Boolean, everPaired: Boolean): String = when {
        saved.isNotBlank() -> saved
        freshInstall && !hasRecords && !everPaired -> Welcomed
        else -> Closed
    }

    /** 本机收下一条新记录之后。[others] 表示此前已经有别的记录，例如从服务器同步来的。 */
    fun captured(saved: String, others: Boolean): String = when {
        saved != Welcomed -> saved
        others -> Closed
        else -> Active
    }

    fun visible(saved: String, shared: Boolean, paired: Boolean): Boolean = saved == Active && !(shared && paired)

    fun open(context: Context, store: Store, everPaired: Boolean) {
        val saved = store.get(Key)
        if (saved.isNotBlank()) return
        // 覆盖安装过的一定是老用户。
        val fresh = runCatching {
            context.packageManager.getPackageInfo(context.packageName, 0).let { it.firstInstallTime == it.lastUpdateTime }
        }.getOrDefault(false)
        store.set(Key, opened(saved, fresh, store.records().isNotEmpty(), everPaired))
    }
}

private const val PrimerDismissed = "notify_primer_dismissed"

/** 手机还不会弹通知，且用户没有表示过只在应用里看。 */
internal fun needsNotifyPrimer(context: Context, store: Store): Boolean =
    !Reminders.canNotify(context) && store.get(PrimerDismissed) != "true"
