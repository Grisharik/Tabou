package dev.tabou.app

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import dev.tabou.app.browser.BrowserPlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var images: ImagePicker? = null
    private var picker: FilePicker? = null
    private var work: BackgroundWork? = null
    private var files: FileSaver? = null
    private var sandbox: SandboxPlugin? = null
    private var browser: BrowserPlugin? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Keeps the chat out of the "recent apps" preview.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(false)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        images = ImagePicker(this, messenger)
        picker = FilePicker(this, messenger)
        work = BackgroundWork(this, messenger)
        files = FileSaver(this, messenger)
        sandbox = SandboxPlugin(this, messenger)
        browser = BrowserPlugin(this).also { it.attach(flutterEngine) }
        MethodChannel(messenger, "tabou/window").setMethodCallHandler { call, result ->
            when (call.method) {
                "keepAwake" -> {
                    val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                    if (call.arguments == true) window.addFlags(flag) else window.clearFlags(flag)
                    result.success(null)
                }
                "openPage" -> try {
                    val page = Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String))
                    startActivity(page.addCategory(Intent.CATEGORY_BROWSABLE))
                    result.success(true)
                } catch (_: ActivityNotFoundException) {
                    result.success(false)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        images?.dispose()
        images = null
        picker?.dispose()
        picker = null
        work?.dispose()
        work = null
        files?.dispose()
        files = null
        sandbox?.dispose()
        sandbox = null
        browser?.detach()
        browser = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Deprecated("The replacement needs a ComponentActivity, which FlutterActivity is not.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (images?.onActivityResult(requestCode, resultCode, data) == true) return
        if (picker?.onActivityResult(requestCode, resultCode, data) == true) return
        if (work?.onActivityResult(requestCode) == true) return
        if (files?.onActivityResult(requestCode, resultCode, data) == true) return
        if (browser?.onActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray,
    ) {
        if (work?.onPermissionResult(requestCode) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}
