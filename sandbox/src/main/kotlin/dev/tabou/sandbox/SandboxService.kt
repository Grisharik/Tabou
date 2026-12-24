package dev.tabou.sandbox

import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Process
import java.io.File
import kotlin.concurrent.thread

/**
 * The only way in. Tabou binds to it, asks once for a pipe, and everything
 * else goes over that pipe, see [Connection].
 *
 * This is an app of its own because Android then keeps it apart from Tabou:
 * whatever the model runs here cannot open the chats or the keys.
 */
class SandboxService : Service() {
    private val manager by lazy {
        val libraries = applicationInfo.nativeLibraryDir
        val arm = Build.SUPPORTED_64_BIT_ABIS.firstOrNull() == "arm64-v8a"
        Manager(
            Environment(
                base = filesDir,
                cache = cacheDir,
                proot = File(libraries, "libproot.so"),
                loader = File(libraries, "libproot-loader.so"),
                distribution = if (arm) Distribution.ARM64 else Distribution.X64,
                nameServers = ::nameServers,
            ),
        )
    }

    private val binder = object : Binder() {
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            if (code != CONNECT) return super.onTransact(code, data, reply, flags)
            data.enforceInterface(DESCRIPTOR)
            requireTabou(getCallingUid())
            val (mine, theirs) = ParcelFileDescriptor.createReliableSocketPair()
            thread {
                Connection(
                    manager,
                    ParcelFileDescriptor.AutoCloseInputStream(mine),
                    ParcelFileDescriptor.AutoCloseOutputStream(mine.dup()),
                ).serve()
            }
            reply!!.writeNoException()
            theirs.writeToParcel(reply, 0)
            theirs.close()
            return true
        }
    }

    override fun onBind(intent: Intent?): IBinder = binder

    /** Any app can bind to an exported service; only Tabou, signed with the same key, gets further. */
    private fun requireTabou(uid: Int) {
        val names = packageManager.getPackagesForUid(uid).orEmpty()
        if (TABOU !in names || packageManager.checkSignatures(uid, Process.myUid()) != PackageManager.SIGNATURE_MATCH) {
            throw SecurityException("not Tabou")
        }
    }

    private fun nameServers(): List<String> {
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val properties = connectivity.getLinkProperties(connectivity.activeNetwork) ?: return emptyList()
        // A scope such as %wlan0 means nothing to the resolver in Ubuntu.
        return properties.dnsServers.filter { !it.isLinkLocalAddress }.mapNotNull { it.hostAddress }
    }

    private companion object {
        const val TABOU = "dev.tabou.app"
        const val DESCRIPTOR = "dev.tabou.sandbox"
        const val CONNECT = IBinder.FIRST_CALL_TRANSACTION
    }
}
