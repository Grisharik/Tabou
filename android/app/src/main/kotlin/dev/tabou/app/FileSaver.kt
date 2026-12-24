package dev.tabou.app

import android.annotation.TargetApi
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.Executors

/** Saves a file to the shared Downloads folder, without a storage permission. */
class FileSaver(private val activity: Activity, messenger: BinaryMessenger) {
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: Pair<ByteArray, MethodChannel.Result>? = null

    init {
        MethodChannel(messenger, "tabou/files").setMethodCallHandler { call, result ->
            if (call.method == "save") save(call, result) else result.notImplemented()
        }
    }

    private fun save(call: MethodCall, result: MethodChannel.Result) {
        val name = call.argument<String>("name")!!
        val data = call.argument<ByteArray>("data")!!
        val type = MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            ?: "application/octet-stream"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            write(result) { download(name, type, data) }
            return
        }
        if (pending != null) {
            result.error("busy", null, null)
            return
        }
        pending = data to result
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            this.type = type
            putExtra(Intent.EXTRA_TITLE, name)
        }
        try {
            activity.startActivityForResult(intent, REQUEST)
        } catch (_: ActivityNotFoundException) {
            pending = null
            result.error("unavailable", null, null)
        }
    }

    @TargetApi(Build.VERSION_CODES.Q)
    private fun download(name: String, type: String, data: ByteArray) {
        val resolver = activity.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, type)
            // Hidden from other apps until it is complete.
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IOException()
        try {
            copy(uri, data)
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
    }

    private fun copy(uri: Uri, data: ByteArray) {
        val out = activity.contentResolver.openOutputStream(uri) ?: throw IOException()
        out.use { it.write(data) }
    }

    private fun write(result: MethodChannel.Result, body: () -> Unit) {
        worker.execute {
            val done = runCatching(body).isSuccess
            activity.runOnUiThread {
                if (done) result.success(true) else result.error("failed", null, null)
            }
        }
    }

    /** Returns whether the result was meant for this class. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val (bytes, result) = pending ?: return true
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(false)
        } else {
            write(result) { copy(uri, bytes) }
        }
        return true
    }

    fun dispose() {
        worker.shutdown()
        pending = null
    }

    private companion object {
        const val REQUEST = 4203
    }
}
