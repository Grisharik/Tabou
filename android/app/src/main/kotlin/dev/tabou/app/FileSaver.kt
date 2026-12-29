package dev.tabou.app

import android.annotation.TargetApi
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * Saves a file to the shared Downloads folder, without a storage permission.
 * "open" makes it, "write" adds a piece, "finish" or "cancel" ends it.
 */
class FileSaver(private val activity: Activity, messenger: BinaryMessenger) {
    private class Target(val uri: Uri, val output: OutputStream, val isDownload: Boolean)

    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private val targets = ConcurrentHashMap<Int, Target>()
    private var lastId = 0

    init {
        MethodChannel(messenger, "tabou/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> open(call, result)
                "write" -> write(call, result)
                "finish" -> finish(call, result)
                "cancel" -> cancel(call, result)
                else -> result.notImplemented()
            }
        }
    }

    private fun open(call: MethodCall, result: MethodChannel.Result) {
        val name = call.argument<String>("name")!!
        val type = MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            ?: "application/octet-stream"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val id = ++lastId
            run(result) {
                targets[id] = download(name, type)
                id
            }
            return
        }
        if (pending != null) {
            result.error("busy", null, null)
            return
        }
        pending = result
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
    private fun download(name: String, type: String): Target {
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
            return Target(uri, output(uri), true)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
    }

    private fun output(uri: Uri): OutputStream =
        activity.contentResolver.openOutputStream(uri) ?: throw IOException()

    private fun write(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Int>("id")!!
        val data = call.argument<ByteArray>("data")!!
        run(result) {
            (targets[id] ?: throw IOException()).output.write(data)
            true
        }
    }

    private fun finish(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Int>("id")!!
        run(result) {
            val target = targets[id] ?: throw IOException()
            target.output.close()
            if (target.isDownload) publish(target.uri)
            targets.remove(id)
            true
        }
    }

    @TargetApi(Build.VERSION_CODES.Q)
    private fun publish(uri: Uri) {
        val values = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
        activity.contentResolver.update(uri, values, null, null)
    }

    private fun cancel(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Int>("id")!!
        run(result) {
            targets.remove(id)?.let(::discard)
            true
        }
    }

    private fun discard(target: Target) {
        runCatching { target.output.close() }
        runCatching {
            val resolver = activity.contentResolver
            if (target.isDownload) resolver.delete(target.uri, null, null)
            else DocumentsContract.deleteDocument(resolver, target.uri)
        }
    }

    private fun run(result: MethodChannel.Result, body: () -> Any) {
        worker.execute {
            val value = runCatching(body).getOrNull()
            activity.runOnUiThread {
                if (value == null) result.error("failed", null, null) else result.success(value)
            }
        }
    }

    /** Returns whether the result was meant for this class. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return true
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
        } else {
            val id = ++lastId
            run(result) {
                targets[id] = Target(uri, output(uri), false)
                id
            }
        }
        return true
    }

    fun dispose() {
        worker.execute { targets.values.forEach(::discard) }
        worker.shutdown()
        pending = null
    }

    private companion object {
        const val REQUEST = 4203
    }
}
