package app.fubiao.mobile.sunset

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.*
import app.fubiao.mobile.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
internal fun rememberTalkAttach(app: AppState, files: List<DraftAttachment>, onImporting: (Boolean) -> Unit,
                                onError: (String) -> Unit, save: (List<DraftAttachment>) -> Unit): (Boolean) -> Unit {
    val current by rememberUpdatedState(files)
    val onSave by rememberUpdatedState(save)
    fun take(uris: List<Uri>, image: Boolean) {
        if (uris.isEmpty()) return
        val before = current
        if (uris.size > MediaImport.MAX_ATTACHMENTS - before.size) {
            onError("最多存 20 件附件，这次选多了，请重新选。")
            return
        }
        onImporting(true)
        app.scope.launch {
            try {
                val added = withContext(Dispatchers.IO) {
                    val batch = mutableListOf<DraftAttachment>()
                    try {
                        for (uri in uris) batch.add(MediaImport.importUri(app.context, app.store, uri, forceImage = image))
                    } catch (error: Exception) {
                        batch.forEach { app.store.attachmentFile(it.id).delete() }
                        throw error
                    }
                    batch
                }
                onSave(before + added)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                onError("这批附件没存下，请重新选择。之前的附件还在。")
            } finally {
                onImporting(false)
            }
        }
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(MediaImport.MAX_ATTACHMENTS)) {
        take(it, true)
    }
    val documents = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { take(it, false) }
    return { photo ->
        if (photo) photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
        else documents.launch(arrayOf("*/*"))
    }
}
