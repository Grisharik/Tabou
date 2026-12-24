package dev.tabou.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Lets the Dart side keep the app alive during long work, see [WorkService]. */
class BackgroundWork(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "tabou/work")
    private var pending: MethodChannel.Result? = null

    init {
        WorkService.onStopRequested = { channel.invokeMethod("stop", null) }
        channel.setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: RuntimeException) {
                // For example, a start that Android does not allow right now.
                result.error("failed", e.javaClass.simpleName, null)
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        (call.arguments as? Map<*, *>)?.let(WorkNotifications::setTexts)
        when (call.method) {
            "start" -> {
                WorkNotifications.clear(activity)
                WorkService.begin(activity)
                result.success(null)
            }
            "stop" -> {
                WorkService.finish()
                if (call.argument<Boolean>("done") == true) {
                    WorkNotifications.tell(activity)
                }
                result.success(null)
            }
            "needsUser" -> {
                WorkNotifications.tell(activity)
                result.success(null)
            }
            "access" -> result.success(
                mapOf(
                    "notifications" to notifications(),
                    "battery" to activity.getSystemService(PowerManager::class.java)
                        .isIgnoringBatteryOptimizations(activity.packageName),
                ),
            )
            "askNotifications" -> askNotifications(result)
            "askBattery" -> askBattery(result)
            else -> result.notImplemented()
        }
    }

    private fun notifications() =
        activity.getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    private fun askNotifications(result: MethodChannel.Result) {
        if (!claim(result)) return
        val permission = Manifest.permission.POST_NOTIFICATIONS
        val prefs = activity.getSharedPreferences("work", Context.MODE_PRIVATE)
        // After two refusals Android no longer shows the question.
        val canAsk = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            activity.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED &&
            (!prefs.getBoolean("asked", false) || activity.shouldShowRequestPermissionRationale(permission))
        if (canAsk) {
            prefs.edit().putBoolean("asked", true).apply()
            activity.requestPermissions(arrayOf(permission), REQUEST)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            open(
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName),
            )
        } else {
            open(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}")))
        }
    }

    // The app is not distributed through Google Play, whose rules limit this.
    @SuppressLint("BatteryLife")
    private fun askBattery(result: MethodChannel.Result) {
        if (!claim(result)) return
        open(
            Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:${activity.packageName}"),
            ),
        )
    }

    private fun claim(result: MethodChannel.Result): Boolean {
        if (pending != null) {
            result.error("busy", null, null)
            return false
        }
        pending = result
        return true
    }

    @Suppress("DEPRECATION")
    private fun open(intent: Intent) {
        try {
            activity.startActivityForResult(intent, REQUEST)
        } catch (_: ActivityNotFoundException) {
            answer()
        }
    }

    private fun answer() {
        val result = pending
        pending = null
        result?.success(null)
    }

    fun onActivityResult(requestCode: Int): Boolean {
        if (requestCode != REQUEST) return false
        answer()
        return true
    }

    fun onPermissionResult(requestCode: Int): Boolean = onActivityResult(requestCode)

    fun dispose() {
        channel.setMethodCallHandler(null)
        WorkService.onStopRequested = null
        pending = null
        // Without the engine nothing works any more.
        WorkService.finish()
    }

    private companion object {
        const val REQUEST = 4205
    }
}
