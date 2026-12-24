package dev.tabou.app

import android.annotation.TargetApi
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Lets the user pick photos with the system picker, which needs no permission.
 *
 * Photos are read, scaled down and re-encoded in memory: nothing is written to
 * disk unencrypted, and EXIF data such as the location is dropped.
 */
class ImagePicker(private val activity: Activity, messenger: BinaryMessenger) {
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var limit = 1
    private var maxSide = 1

    init {
        MethodChannel(messenger, "tabou/images").setMethodCallHandler { call, result ->
            if (call.method == "pick") pick(call, result) else result.notImplemented()
        }
    }

    private fun pick(call: MethodCall, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", null, null)
            return
        }
        limit = call.argument<Int>("limit")!!
        maxSide = call.argument<Int>("maxSide")!!
        pending = result
        try {
            activity.startActivityForResult(photoPicker() ?: documentPicker(), REQUEST)
        } catch (_: ActivityNotFoundException) {
            try {
                activity.startActivityForResult(documentPicker(), REQUEST)
            } catch (_: ActivityNotFoundException) {
                pending = null
                result.error("unavailable", null, null)
            }
        }
    }

    private fun photoPicker(): Intent? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return null
        return Intent(MediaStore.ACTION_PICK_IMAGES).apply {
            type = "image/*"
            // The system rejects a maximum of one.
            if (limit > 1) {
                putExtra(
                    MediaStore.EXTRA_PICK_IMAGES_MAX,
                    limit.coerceAtMost(MediaStore.getPickImagesMaxLimit()),
                )
            }
        }
    }

    private fun documentPicker() = Intent(Intent.ACTION_GET_CONTENT).apply {
        type = "image/*"
        addCategory(Intent.CATEGORY_OPENABLE)
        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, limit > 1)
    }

    /** Returns whether the result was meant for this picker. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return true
        pending = null
        val clip = data?.clipData
        val uris = when {
            resultCode != Activity.RESULT_OK || data == null -> emptyList()
            clip != null -> (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
            else -> listOfNotNull(data.data)
        }.take(limit)
        val side = maxSide
        worker.execute {
            val images = try {
                uris.map { encode(it, side) }
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            }
            activity.runOnUiThread {
                if (images == null) result.error("unreadable", null, null) else result.success(images)
            }
        }
        return true
    }

    fun dispose() = worker.shutdown()

    private fun encode(uri: Uri, side: Int): Map<String, Any> {
        val source = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            decode(uri, side)
        } else {
            decodeLegacy(uri, side)
        }
        // JPEG has no transparency; without this it would turn black.
        val flat = Bitmap.createBitmap(source.width, source.height, Bitmap.Config.ARGB_8888)
        Canvas(flat).apply {
            drawColor(Color.WHITE)
            drawBitmap(source, 0f, 0f, null)
        }
        source.recycle()
        val out = ByteArrayOutputStream()
        flat.compress(Bitmap.CompressFormat.JPEG, 85, out)
        val image = mapOf(
            "bytes" to out.toByteArray(),
            "width" to flat.width,
            "height" to flat.height,
        )
        flat.recycle()
        return image
    }

    @TargetApi(Build.VERSION_CODES.P)
    private fun decode(uri: Uri, side: Int): Bitmap =
        ImageDecoder.decodeBitmap(
            ImageDecoder.createSource(activity.contentResolver, uri),
        ) { decoder, info, _ ->
            // Hardware bitmaps cannot be drawn on a software canvas.
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val scale = side.toDouble() / max(info.size.width, info.size.height)
            if (scale < 1) {
                decoder.setTargetSize(
                    (info.size.width * scale).roundToInt().coerceAtLeast(1),
                    (info.size.height * scale).roundToInt().coerceAtLeast(1),
                )
            }
        }

    private fun decodeLegacy(uri: Uri, side: Int): Bitmap {
        val resolver = activity.contentResolver
        fun <T> read(body: (InputStream) -> T): T =
            (resolver.openInputStream(uri) ?: throw IOException()).use(body)

        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        read { BitmapFactory.decodeStream(it, null, options) }
        val longest = max(options.outWidth, options.outHeight)
        options.inJustDecodeBounds = false
        options.inSampleSize = 1
        while (longest / (options.inSampleSize * 2) >= side) options.inSampleSize *= 2
        val bitmap = read { BitmapFactory.decodeStream(it, null, options) } ?: throw IOException()

        val turn = when (
            read {
                ExifInterface(it).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            }
        ) {
            ExifInterface.ORIENTATION_ROTATE_90 -> 90f
            ExifInterface.ORIENTATION_ROTATE_180 -> 180f
            ExifInterface.ORIENTATION_ROTATE_270 -> 270f
            else -> 0f
        }
        val scale = (side.toFloat() / max(bitmap.width, bitmap.height)).coerceAtMost(1f)
        val matrix = Matrix().apply {
            postScale(scale, scale)
            postRotate(turn)
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }

    private companion object {
        const val REQUEST = 4201
    }
}
