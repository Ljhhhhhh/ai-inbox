package app.fubiao.mobile

import android.content.Context
import android.database.DatabaseErrorHandler
import android.database.sqlite.SQLiteDatabase
import androidx.work.WorkManager
import java.io.File
import java.security.KeyStore
import javax.crypto.SecretKey

/**
 * 2026-12-26 以前的浮标试用包用旧名字存数据。覆盖安装后搬到新名字下，记录、待传内容和配对都不丢。
 * 旧名字只准出现在这里；确认没有设备还装着旧包后，整份删掉。
 */
internal object OldNames {
    private const val KEY = "app.shiye.mobile.device"

    /** 要在打开新库之前调用。中途失败就抛出，旧库原样留着，下次再搬；绝不拿空库顶上。 */
    fun moveDatabase(context: Context) {
        val old = context.getDatabasePath("shiye.db")
        val new = context.getDatabasePath(DATABASE)
        if (!old.exists() || new.exists()) return
        val keep = DatabaseErrorHandler { } // 默认处理会删掉打不开的库
        SQLiteDatabase.openDatabase(old.path, null, SQLiteDatabase.OPEN_READWRITE, keep).use { db ->
            // 没并回主文件的写入都在 WAL 里，只改主文件的名字会丢掉它们。
            db.rawQuery("PRAGMA wal_checkpoint(TRUNCATE)", null).use { check(it.moveToFirst() && it.getInt(0) == 0) { "旧数据暂时搬不动，请重新打开。" } }
        }
        val wal = File(old.path + "-wal")
        check(wal.length() == 0L && old.renameTo(new)) { "旧数据暂时搬不动，请重新打开。" }
        // 内容都已并进主文件，剩下的只是空的附属文件。
        for (tail in listOf("-wal", "-shm", "-journal")) File(old.path + tail).delete()
    }

    fun tokenKey(): SecretKey? = keys().getKey(KEY, null) as? SecretKey
    fun forgetTokenKey() = keys().deleteEntry(KEY)
    private fun keys() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    /** 旧任务指着改名前的类，留着只会反复失败。 */
    fun cancelWork(context: Context) = WorkManager.getInstance(context).run {
        cancelUniqueWork("shiye-sync")
        cancelUniqueWork("shiye-refresh")
    }
}
