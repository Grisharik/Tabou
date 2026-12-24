package dev.tabou.app.browser

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.view.View
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * Connects the browsers to Dart: `tabou/browser` and the view `tabou/browser_view`.
 * Every chat has its own [BrowserHost]; Dart names it in each call.
 */
class BrowserPlugin(private val activity: Activity) {
    private var channel: MethodChannel? = null
    private val hosts = mutableMapOf<String, BrowserHost>()

    fun attach(engine: FlutterEngine) {
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "tabou/browser")
        channel.setMethodCallHandler(::handle)
        engine.platformViewsController.registry.registerViewFactory(
            "tabou/browser_view",
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
                    val host = host(args as String)
                    val frame = host.createFrame(context)
                    return object : PlatformView {
                        override fun getView(): View = frame
                        override fun dispose() = host.releaseFrame(frame)
                    }
                }
            },
        )
        this.channel = channel
    }

    private fun host(id: String) = hosts.getOrPut(id) {
        BrowserHost(activity) { event, data ->
            channel?.invokeMethod(event, mapOf("browser" to id, "data" to data))
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != BrowserHost.CHOOSER_REQUEST) return false
        // Only the browser whose page has asked has something to answer.
        hosts.values.forEach { it.onChosen(resultCode, data) }
        return true
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
        hosts.values.forEach { it.dispose() }
        hosts.clear()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val browser = call.argument<String>("browser")!!
        if (call.method == "dispose") {
            hosts.remove(browser)?.dispose()
            return result.success(null)
        }
        val host = host(browser)
        fun id() = call.argument<Int>("id")
        try {
            when (call.method) {
                "open" -> host.open(call.argument<String>("url")!!, call.argument<Boolean>("newTab") == true)
                "switch" -> host.switchTo(id()!!)
                "close" -> host.close(id()!!)
                "closeAll" -> host.closeAll()
                "back" -> host.back()
                "forward" -> host.forward()
                "reload" -> host.reload()
                "stop" -> host.stop()
                "setModelControl" -> host.setModelControl(call.argument<Boolean>("model") == true)
                "clearData" -> {
                    // Sites keep their data for all browsers together.
                    hosts.values.forEach { it.closeAll() }
                    return host.clearData { result.success(host.state()) }
                }
                "eval" -> return host.evaluate(call.argument<String>("script")!!) { result.success(it) }
                "screenshot" -> return result.success(
                    host.screenshot(call.argument<Int>("maxSide")!!, call.argument<List<Double>>("rect")),
                )
                "state" -> Unit
                else -> return result.notImplemented()
            }
            result.success(host.state())
        } catch (e: BrowserException) {
            result.error(e.code, e.message, null)
        } catch (e: RuntimeException) {
            // For example no WebView package on the device.
            result.error("failed", e.javaClass.simpleName, null)
        } catch (_: OutOfMemoryError) {
            result.error("failed", "out of memory", null)
        }
    }
}
