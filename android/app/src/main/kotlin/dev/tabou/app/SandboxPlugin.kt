package dev.tabou.app

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.provider.Settings
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.FileNotFoundException
import java.io.IOException
import java.util.concurrent.Executors
import kotlin.concurrent.thread

/**
 * Installs the companion app and carries bytes to and from it. What they mean
 * is known to lib/agent/sandbox/android_sandbox.dart and to the companion.
 */
class SandboxPlugin(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "tabou/sandbox").apply { setMethodCallHandler(::handle) }
    private val main = Handler(Looper.getMainLooper())
    private val writer = Executors.newSingleThreadExecutor()
    private var link: Link? = null
    private var disposed = false

    private val installStatus = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = onInstallStatus(intent)
    }

    init {
        val filter = IntentFilter(INSTALL_ACTION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.registerReceiver(installStatus, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            activity.registerReceiver(installStatus, filter, "$PACKAGE.none", null)
        }
    }

    fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        activity.unregisterReceiver(installStatus)
        link?.close()
        writer.shutdown()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "app" -> result.success(appState())
            "installApp" -> installApp(result)
            "connect" -> connect(result)
            "send" -> {
                val data = call.arguments as ByteArray
                val target = link
                writer.execute {
                    try {
                        target?.output?.write(data)
                    } catch (_: IOException) {
                        // The reader notices as well and reports the end.
                    }
                }
                result.success(null)
            }
            "disconnect" -> {
                link?.close()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun appState(): String {
        if (Build.SUPPORTED_64_BIT_ABIS.none { it == "arm64-v8a" || it == "x86_64" } ||
            Build.VERSION.SDK_INT < Build.VERSION_CODES.O
        ) {
            return "unsupported"
        }
        val installed = try {
            @Suppress("DEPRECATION")
            activity.packageManager.getPackageInfo(COMPANION, 0).versionCode
        } catch (_: PackageManager.NameNotFoundException) {
            return "missing"
        }
        return when {
            // Someone else's app under this name must not get a single byte.
            activity.packageManager.checkSignatures(PACKAGE, COMPANION) != PackageManager.SIGNATURE_MATCH -> "foreign"
            installed < VERSION -> "missing"
            else -> "ok"
        }
    }

    // ------------------------------------------------------------ installing

    private fun installApp(result: MethodChannel.Result) {
        val installer = activity.packageManager
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return result.success("unsupported")
        if (!installer.canRequestPackageInstalls()) {
            // The user allows it there, comes back and presses the button again.
            activity.startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$PACKAGE")),
            )
            return result.success("permission")
        }
        thread {
            val answer = try {
                commitInstall(installer.packageInstaller)
                "started"
            } catch (_: FileNotFoundException) {
                "notBundled"
            } catch (e: Exception) {
                "failed"
            }
            main.post { result.success(answer) }
        }
    }

    private fun commitInstall(installer: PackageInstaller) {
        activity.assets.open("sandbox.apk").use { apk ->
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(COMPANION)
            val id = installer.createSession(params)
            installer.openSession(id).use { session ->
                session.openWrite("sandbox.apk", 0, -1).use {
                    apk.copyTo(it)
                    session.fsync(it)
                }
                val intent = Intent(INSTALL_ACTION).setPackage(PACKAGE)
                // The system adds the outcome to the intent, so it must be mutable.
                val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                session.commit(
                    PendingIntent.getBroadcast(activity, id, intent, PendingIntent.FLAG_UPDATE_CURRENT or mutable)
                        .intentSender,
                )
            }
        }
    }

    private fun onInstallStatus(intent: Intent) {
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                activity.startActivity(confirm)
            }
            else -> channel.invokeMethod(
                "installed",
                when (status) {
                    PackageInstaller.STATUS_SUCCESS -> "ok"
                    PackageInstaller.STATUS_FAILURE_ABORTED -> "cancelled"
                    PackageInstaller.STATUS_FAILURE_BLOCKED -> "blocked"
                    PackageInstaller.STATUS_FAILURE_CONFLICT -> "conflict"
                    PackageInstaller.STATUS_FAILURE_STORAGE -> "storage"
                    else -> "failed"
                },
            )
        }
    }

    // ------------------------------------------------------------ connection

    private fun connect(result: MethodChannel.Result) {
        if (appState() != "ok") return result.success(false)
        link?.close()
        link = Link(result).also(Link::open)
    }

    private inner class Link(private var pending: MethodChannel.Result?) : ServiceConnection {
        private var socket: ParcelFileDescriptor? = null
        private var bound = false
        var output: ParcelFileDescriptor.AutoCloseOutputStream? = null
            private set

        fun open() {
            val intent = Intent().setComponent(ComponentName(COMPANION, "$COMPANION.SandboxService"))
            bound = true
            val ok = try {
                activity.bindService(intent, this, Context.BIND_AUTO_CREATE or Context.BIND_IMPORTANT)
            } catch (_: SecurityException) {
                false
            }
            if (!ok) close()
        }

        override fun onServiceConnected(name: ComponentName, service: IBinder) {
            if (socket != null || link !== this) return
            val data = Parcel.obtain()
            val reply = Parcel.obtain()
            try {
                data.writeInterfaceToken(COMPANION)
                service.transact(IBinder.FIRST_CALL_TRANSACTION, data, reply, 0)
                reply.readException()
                socket = ParcelFileDescriptor.CREATOR.createFromParcel(reply)
            } catch (_: Exception) {
                return close()
            } finally {
                data.recycle()
                reply.recycle()
            }
            output = ParcelFileDescriptor.AutoCloseOutputStream(socket!!.dup())
            val input = ParcelFileDescriptor.AutoCloseInputStream(socket)
            answer(true)
            thread { read(input) }
        }

        override fun onServiceDisconnected(name: ComponentName) = close()
        override fun onBindingDied(name: ComponentName) = close()
        override fun onNullBinding(name: ComponentName) = close()

        private fun read(input: ParcelFileDescriptor.AutoCloseInputStream) {
            val buffer = ByteArray(64 * 1024)
            try {
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    val data = buffer.copyOf(n)
                    main.post { if (link === this && !disposed) channel.invokeMethod("data", data) }
                }
            } catch (_: IOException) {
            }
            main.post(::close)
        }

        private fun answer(ok: Boolean) {
            pending?.success(ok)
            pending = null
        }

        /** Main thread only. Safe to call twice. */
        fun close() {
            answer(false)
            if (bound) {
                bound = false
                activity.unbindService(this)
                // Closing alone would leave the reader waiting for ever.
                try {
                    socket?.let { Os.shutdown(it.fileDescriptor, OsConstants.SHUT_RDWR) }
                } catch (_: ErrnoException) {
                }
                for (part in listOf(output, socket)) {
                    try {
                        part?.close()
                    } catch (_: IOException) {
                    }
                }
            }
            if (link === this) {
                link = null
                if (!disposed) channel.invokeMethod("closed", null)
            }
        }
    }

    private companion object {
        const val PACKAGE = "dev.tabou.app"
        const val COMPANION = "dev.tabou.sandbox"
        const val INSTALL_ACTION = "dev.tabou.app.SANDBOX_INSTALL"

        /** The oldest companion this app can talk to; see sandbox/build.gradle.kts. */
        const val VERSION = 1
    }
}
