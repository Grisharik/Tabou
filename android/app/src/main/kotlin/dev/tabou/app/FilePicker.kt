package dev.tabou.app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * Lets the user pick files of any type with the system picker, which needs no
 * permission. "pick" names the chosen files; "open", "read" and "close" hand one
 * over piece by piece.
 */
class FilePicker(private val activity: Activity, messenger: BinaryMessenger) {
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var limit = 1
    private val streams = ConcurrentHashMap<Int, InputStream>()
    private var lastId = 0

    init {
        MethodChannel(messenger, "tabou/pick").setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pick(call, result)
                "open" -> open(call, result)
                "read" -> read(call, result)
                "close" -> close(call, result)
                else -> result.notImplemented()
            }
        }
    }

    private fun pick(call: MethodCall, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", null, null)
            return
        }
        limit = call.argument<Int>("limit")!!
        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
            type = "*/*"
            addCategory(Intent.CATEGORY_OPENABLE)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, limit > 1)
        }
        pending = result
        try {
            activity.startActivityForResult(intent, REQUEST)
        } catch (_: ActivityNotFoundException) {
            pending = null
            result.error("unavailable", null, null)
        }
    }

    /** Returns whether the result was meant for this picker. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return true
        pending = null
        val clip = data?.clipData
        // Only content://: a file:// address could point at the app's own data.
        val uris = when {
            resultCode != Activity.RESULT_OK || data == null -> emptyList()
            clip != null -> (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
            else -> listOfNotNull(data.data)
        }.filter { it.scheme == "content" }.take(limit)
        // The provider may be slow, for example a cloud drive.
        run(result) { uris.map(::describe) }
        return true
    }

    private fun read(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Int>("id")!!
        run(result) { piece(streams[id] ?: throw IOException()) }
    }

    private fun open(call: MethodCall, result: MethodChannel.Result) {
        val uri = Uri.parse(call.argument<String>("uri")!!)
        val id = ++lastId
        run(result) {
            streams[id] = activity.contentResolver.openInputStream(uri) ?: throw IOException()
            id
        }
    }

    private fun close(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Int>("id")!!
        run(result) {
            streams.remove(id)?.close()
            true
        }
    }

    private fun run(result: MethodChannel.Result, body: () -> Any) {
        worker.execute {
            val value = try {
                body()
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            }
            activity.runOnUiThread {
                if (value == null) result.error("unreadable", null, null) else result.success(value)
            }
        }
    }

    private fun describe(uri: Uri): Map<String, Any?> {
        val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        var name: String? = null
        var size: Long? = null
        try {
            activity.contentResolver.query(uri, columns, null, null, null)?.use {
                if (it.moveToFirst()) {
                    val nameAt = it.getColumnIndex(columns[0])
                    val sizeAt = it.getColumnIndex(columns[1])
                    if (nameAt >= 0 && !it.isNull(nameAt)) name = it.getString(nameAt)
                    if (sizeAt >= 0 && !it.isNull(sizeAt)) size = it.getLong(sizeAt)
                }
            }
        } catch (_: Exception) {
        }
        return mapOf(
            "uri" to uri.toString(),
            "name" to (name ?: uri.lastPathSegment ?: "file"),
            "size" to size,
        )
    }

    private fun piece(input: InputStream): ByteArray {
        val buffer = ByteArray(PIECE)
        var length = 0
        while (length < PIECE) {
            val count = input.read(buffer, length, PIECE - length)
            if (count < 0) break
            length += count
        }
        return if (length == PIECE) buffer else buffer.copyOf(length)
    }

    fun dispose() {
        worker.execute { streams.values.forEach { runCatching(it::close) } }
        worker.shutdown()
        pending = null
    }

    private companion object {
        const val REQUEST = 4207
        const val PIECE = 4 shl 20
    }
}
