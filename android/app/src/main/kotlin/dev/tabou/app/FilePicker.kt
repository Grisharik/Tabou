package dev.tabou.app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.concurrent.Executors

/**
 * Lets the user pick files of any type with the system picker, which needs no
 * permission. "pick" names the chosen files, "read" returns the content of one.
 */
class FilePicker(private val activity: Activity, messenger: BinaryMessenger) {
    private class TooLarge : IOException()

    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var limit = 1

    init {
        MethodChannel(messenger, "tabou/pick").setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pick(call, result)
                "read" -> read(call, result)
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
        run(result) { uris.map { mapOf("uri" to it.toString(), "name" to nameOf(it)) } }
        return true
    }

    private fun read(call: MethodCall, result: MethodChannel.Result) {
        val uri = Uri.parse(call.argument<String>("uri")!!)
        val max = call.argument<Int>("max")!!
        run(result) { content(uri, max) }
    }

    private fun run(result: MethodChannel.Result, body: () -> Any) {
        worker.execute {
            var error = "unreadable"
            val value = try {
                body()
            } catch (_: TooLarge) {
                error = "too_large"
                null
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            }
            activity.runOnUiThread {
                if (value == null) result.error(error, null, null) else result.success(value)
            }
        }
    }

    private fun nameOf(uri: Uri): String {
        val columns = arrayOf(OpenableColumns.DISPLAY_NAME)
        val name = try {
            activity.contentResolver.query(uri, columns, null, null, null)?.use {
                if (it.moveToFirst() && !it.isNull(0)) it.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
        return name ?: uri.lastPathSegment ?: "file"
    }

    private fun content(uri: Uri, max: Int): ByteArray {
        val input = activity.contentResolver.openInputStream(uri) ?: throw IOException()
        input.use {
            val out = ByteArrayOutputStream(it.available().coerceIn(1 shl 16, max))
            val buffer = ByteArray(1 shl 16)
            while (true) {
                val count = it.read(buffer)
                if (count < 0) return out.toByteArray()
                if (out.size() + count > max) throw TooLarge()
                out.write(buffer, 0, count)
            }
        }
    }

    fun dispose() {
        worker.shutdown()
        pending = null
    }

    private companion object {
        const val REQUEST = 4207
    }
}
