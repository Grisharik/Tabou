package dev.tabou.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Holds the process while a model works. The work itself is done by the Dart
 * side; this only tells Android, and the user, that it goes on.
 */
class WorkService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            onStopRequested?.invoke()
            // The Dart side ends the service; without it nobody else would.
            if (onStopRequested == null) stopSelf()
            return START_NOT_STICKY
        }
        // Must follow every startForegroundService, or Android ends the app.
        val notification = WorkNotifications.working(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                WorkNotifications.WORKING,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(WorkNotifications.WORKING, notification)
        }
        running = this
        starting = false
        if (stopWhenStarted) {
            stopWhenStarted = false
            stopSelf()
            return START_NOT_STICKY
        }
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tabou:work")
                .apply { acquire(MAX_WORK) }
        }
        return START_NOT_STICKY
    }

    /** The user swiped the app away: the work is over. */
    override fun onTaskRemoved(rootIntent: Intent?) = stopSelf()

    override fun onDestroy() {
        if (running === this) running = null
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        super.onDestroy()
    }

    companion object {
        const val ACTION_STOP = "dev.tabou.app.STOP_WORK"
        private const val MAX_WORK = 12 * 60 * 60 * 1000L

        // All on the main thread.
        var onStopRequested: (() -> Unit)? = null
        private var running: WorkService? = null
        private var starting = false
        private var stopWhenStarted = false

        /**
         * A service that was asked for but has not started yet must first show
         * its notification: stopping it earlier would crash the app.
         */
        fun finish() {
            val service = running
            if (service != null) {
                service.stopSelf()
                running = null
            } else if (starting) {
                // A second call before the start must not take this back.
                stopWhenStarted = true
            }
            starting = false
        }

        fun begin(context: Context) {
            stopWhenStarted = false
            starting = true
            val intent = Intent(context, WorkService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: RuntimeException) {
                starting = false
                throw e
            }
        }
    }
}

object WorkNotifications {
    const val WORKING = 1
    private const val NEWS = 2
    private const val CHANNEL_WORK = "work"
    private const val CHANNEL_NEWS = "news"

    /** In the language of the app: the Dart side sends them with every call. */
    private var texts: Map<*, *> = emptyMap<String, String>()

    fun setTexts(values: Map<*, *>) {
        texts = texts + values
    }

    private fun text(key: String) = texts[key] as? String ?: "Tabou"

    private fun manager(context: Context): NotificationManager {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannels(
                listOf(
                    NotificationChannel(CHANNEL_WORK, text("work"), NotificationManager.IMPORTANCE_LOW),
                    NotificationChannel(CHANNEL_NEWS, text("news"), NotificationManager.IMPORTANCE_DEFAULT),
                ),
            )
        }
        return manager
    }

    @Suppress("DEPRECATION")
    private fun builder(context: Context, channel: String): Notification.Builder {
        val open = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channel)
        } else {
            Notification.Builder(context)
        }
        return builder
            .setSmallIcon(R.drawable.ic_work)
            .setContentIntent(open)
    }

    fun working(context: Context): Notification {
        manager(context)
        val stop = PendingIntent.getService(
            context,
            0,
            Intent(context, WorkService::class.java).setAction(WorkService.ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return builder(context, CHANNEL_WORK)
            .setContentTitle(text("title"))
            .setContentText(text("text"))
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null, text("stop"), stop).build())
            .build()
    }

    /** Shown when the user is elsewhere. Nothing from a chat may be in it. */
    fun tell(context: Context) {
        val notification = builder(context, CHANNEL_NEWS)
            .setContentTitle(text("title"))
            .setContentText(text("text"))
            .setAutoCancel(true)
            .build()
        // Without the permission Android drops it silently.
        manager(context).notify(NEWS, notification)
    }

    fun clear(context: Context) = manager(context).cancel(NEWS)
}
