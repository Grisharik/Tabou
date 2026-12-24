package dev.tabou.app.browser

import android.annotation.SuppressLint
import android.annotation.TargetApi
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.net.http.SslError
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.webkit.ClientCertRequest
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.HttpAuthHandler
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.ServiceWorkerController
import android.webkit.SslErrorHandler
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.WebViewDatabase
import android.widget.FrameLayout
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

class BrowserException(val code: String, message: String) : Exception(message)

/**
 * The tabs of one chat. While no Flutter view shows the browser, the WebViews stay attached
 * and laid out behind the Flutter view, so that pages keep working for the model.
 */
class BrowserHost(
    private val activity: Activity,
    private val emit: (String, Any?) -> Unit,
) {
    private class Tab(val id: Int, var web: WebView) {
        var url = ""
        var title = ""
        var progress = 0
        var loading = false
        var error: String? = null

        /** Where the current navigation is going, and where it failed. */
        var target = ""
        var failed: String? = null

        /** The renderer died: the new WebView is still empty. */
        var lost = false
    }

    private val tabs = mutableListOf<Tab>()
    private var active: Tab? = null
    private var nextId = 1
    private var modelControl = false
    private var parking: FrameLayout? = null
    private var frame: FrameLayout? = null
    private var chooser: ValueCallback<Array<Uri>>? = null

    // ---------------------------------------------------------------- commands

    fun open(url: String, newTab: Boolean) {
        if (!allowed(url)) throw BrowserException("scheme", "Only http and https addresses open.")
        val tab = active.takeUnless { newTab } ?: run {
            if (tabs.size >= MAX_TABS) throw BrowserException("tabs", "Too many tabs.")
            add().also { activate(it) }
        }
        load(tab, url)
    }

    fun switchTo(id: Int) = activate(find(id))

    fun close(id: Int) {
        val tab = find(id)
        val index = tabs.indexOf(tab)
        tabs.removeAt(index)
        destroy(tab.web)
        if (active === tab) {
            active = null
            tabs.getOrNull(index.coerceAtMost(tabs.size - 1))?.let { activate(it) }
        }
        changed()
    }

    fun closeAll() {
        tabs.forEach { destroy(it.web) }
        tabs.clear()
        active = null
        changed()
    }

    fun back() {
        active?.web?.takeIf { it.canGoBack() }?.goBack()
    }

    fun forward() {
        active?.web?.takeIf { it.canGoForward() }?.goForward()
    }

    fun reload() {
        val tab = active ?: return
        if (tab.lost || tab.error != null) load(tab, tab.url) else tab.web.reload()
    }

    fun stop() {
        val tab = active ?: return
        tab.web.stopLoading()
        tab.loading = false
        changed()
    }

    fun setModelControl(model: Boolean) {
        modelControl = model
        tabs.forEach { it.web.settings.javaScriptCanOpenWindowsAutomatically = model }
        if (!model) return
        // The model never raises the keyboard; drop the one the user left open.
        // Not one that belongs to another chat or to the message field.
        active?.web?.takeIf { it.hasFocus() }?.let {
            it.clearFocus()
            (activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
                .hideSoftInputFromWindow(it.windowToken, 0)
        }
    }

    fun evaluate(script: String, done: (String?) -> Unit) {
        val tab = active ?: throw BrowserException("noTab", "No page is open.")
        tab.web.evaluateJavascript(script) { done(it) }
    }

    /** [part] is left, top, right and bottom as fractions of the visible page. */
    fun screenshot(maxSide: Int, part: List<Double>?): Map<String, Any> {
        val web = active?.web ?: throw BrowserException("noTab", "No page is open.")
        if (web.width <= 0 || web.height <= 0) {
            throw BrowserException("failed", "The page has no size yet.")
        }
        val (left, top, right, bottom) = part ?: listOf(0.0, 0.0, 1.0, 1.0)
        val width = (web.width * (right - left)).toFloat().coerceAtLeast(1f)
        val height = (web.height * (bottom - top)).toFloat().coerceAtLeast(1f)
        // Drawn larger than on the screen, a small picture shows more detail.
        val scale = (maxSide / max(width, height)).coerceAtMost(if (part == null) 1f else 2f)
        val bitmap = Bitmap.createBitmap(
            (width * scale).roundToInt().coerceAtLeast(1),
            (height * scale).roundToInt().coerceAtLeast(1),
            Bitmap.Config.ARGB_8888,
        )
        Canvas(bitmap).apply {
            drawColor(Color.WHITE)
            scale(scale, scale)
            translate(
                -web.scrollX - (web.width * left).toFloat(),
                -web.scrollY - (web.height * top).toFloat(),
            )
            web.draw(this)
        }
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 80, out)
        val image = mapOf("bytes" to out.toByteArray(), "width" to bitmap.width, "height" to bitmap.height)
        bitmap.recycle()
        return image
    }

    /** Closes the tabs and forgets everything sites have stored. */
    fun clearData(done: () -> Unit) {
        closeAll()
        // Before Chromium starts, the whole profile can simply be removed: that
        // also covers what the APIs below do not reach, such as service workers.
        if (!webViewUsed) File(activity.applicationInfo.dataDir, "app_webview").deleteRecursively()
        webViewUsed = true
        WebView(activity).apply {
            clearCache(true)
            clearFormData()
            clearHistory()
            destroy()
        }
        WebStorage.getInstance().deleteAllData()
        GeolocationPermissions.getInstance().clearAll()
        @Suppress("DEPRECATION")
        WebViewDatabase.getInstance(activity).run {
            clearFormData()
            clearHttpAuthUsernamePassword()
        }
        CookieManager.getInstance().removeAllCookies {
            CookieManager.getInstance().flush()
            done()
        }
    }

    fun state(): Map<String, Any?> = mapOf(
        "active" to active?.id,
        "tabs" to tabs.map {
            mapOf(
                "id" to it.id,
                "url" to it.url,
                "title" to it.title,
                "progress" to it.progress,
                "loading" to it.loading,
                "canGoBack" to it.web.canGoBack(),
                "canGoForward" to it.web.canGoForward(),
                "error" to it.error,
            )
        },
    )

    fun dispose() {
        answerChooser(null)
        tabs.forEach { destroy(it.web) }
        tabs.clear()
        active = null
        (parking?.parent as? ViewGroup)?.removeView(parking)
        parking = null
        frame = null
    }

    // ------------------------------------------------------------------- views

    fun createFrame(context: Context): FrameLayout = FrameLayout(context).also {
        frame = it
        place()
    }

    fun releaseFrame(released: FrameLayout) {
        if (frame !== released) return
        frame = null
        place()
        released.removeAllViews()
    }

    private fun parkingLot(): FrameLayout = parking ?: FrameLayout(activity).also {
        val density = activity.resources.displayMetrics.density
        it.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        it.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
        // Index 0: behind the Flutter view, at the size of an ordinary phone.
        activity.findViewById<ViewGroup>(android.R.id.content).addView(
            it,
            0,
            FrameLayout.LayoutParams((360 * density).toInt(), (740 * density).toInt()),
        )
        parking = it
    }

    /** Puts every WebView where it belongs now. */
    private fun place() {
        for (tab in tabs) {
            val shown = tab === active
            val home = frame?.takeIf { shown } ?: parkingLot()
            if (tab.web.parent !== home) {
                (tab.web.parent as? ViewGroup)?.removeView(tab.web)
                home.addView(
                    tab.web,
                    FrameLayout.LayoutParams(MATCH, MATCH),
                )
            }
            tab.web.visibility = if (shown) View.VISIBLE else View.INVISIBLE
        }
    }

    private fun activate(tab: Tab) {
        active = tab
        place()
        changed()
    }

    // -------------------------------------------------------------------- tabs

    private fun find(id: Int) = tabs.firstOrNull { it.id == id }
        ?: throw BrowserException("noTab", "There is no such tab.")

    private fun add(): Tab {
        val tab = Tab(nextId++, createWebView())
        configure(tab)
        tabs.add(tab)
        return tab
    }

    private fun load(tab: Tab, url: String) {
        tab.url = url
        tab.target = url
        tab.failed = null
        tab.title = ""
        tab.error = null
        tab.lost = false
        tab.loading = true
        tab.progress = 0
        tab.web.loadUrl(url)
        changed()
    }

    private fun destroy(web: WebView) {
        (web.parent as? ViewGroup)?.removeView(web)
        web.stopLoading()
        web.destroy()
    }

    private fun changed() = emit("state", state())

    private fun notice(text: String) = emit("notice", mapOf("text" to text))

    private fun allowed(url: String): Boolean {
        if (url == "about:blank") return true
        val scheme = Uri.parse(url).scheme?.lowercase()
        return scheme == "http" || scheme == "https"
    }

    /** Whether the user is looking at this tab and is the one using it. */
    private fun userSees(tab: Tab) =
        !modelControl && tab === active && frame?.isAttachedToWindow == true

    private fun createWebView(): WebView {
        webViewUsed = true
        WebView.setWebContentsDebuggingEnabled(false)
        ServiceWorkerController.getInstance().serviceWorkerWebSettings.run {
            allowFileAccess = false
            allowContentAccess = false
        }
        return WebView(activity)
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun configure(tab: Tab) {
        val web = tab.web
        web.settings.run {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            @Suppress("DEPRECATION")
            allowFileAccessFromFileURLs = false
            @Suppress("DEPRECATION")
            allowUniversalAccessFromFileURLs = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            setGeolocationEnabled(false)
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = modelControl
            useWideViewPort = true
            loadWithOverviewMode = true
            builtInZoomControls = true
            displayZoomControls = false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) safeBrowsingEnabled = false
        }
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, false)
        web.webViewClient = client(tab)
        web.webChromeClient = chrome(tab)
        web.setDownloadListener { _, _, _, _, _ -> notice("File downloads are not supported") }
    }

    private fun client(tab: Tab) = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            val url = request.url.toString()
            if (allowed(url)) {
                if (request.isForMainFrame) {
                    tab.target = url
                    tab.failed = null
                }
                return false
            }
            // Frames may use these for their own content.
            val own = request.url.scheme?.lowercase() in setOf("about", "data", "blob")
            if (!request.isForMainFrame && own) return false
            if (request.isForMainFrame) notice("Links of this kind do not open")
            return true
        }

        override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
            if (!allowed(url)) {
                view.stopLoading()
                view.loadUrl("about:blank")
                return
            }
            tab.url = url
            if (url != tab.failed) tab.error = null
            tab.loading = true
            changed()
        }

        override fun onPageFinished(view: WebView, url: String) {
            tab.loading = false
            tab.progress = 100
            changed()
        }

        override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
            if (!allowed(url)) return
            tab.url = url
            changed()
        }

        override fun onReceivedError(
            view: WebView,
            request: WebResourceRequest,
            error: WebResourceError,
        ) {
            if (!request.isForMainFrame) return
            tab.error = error.description.toString()
            tab.loading = false
            changed()
        }

        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
            handler.cancel()
            // Also reported for parts of a page; only the page itself shows it.
            if (error.url != tab.target && error.url != tab.url) return
            tab.url = error.url
            tab.failed = error.url
            tab.error = "The certificate of the site did not pass the check"
            tab.loading = false
            changed()
        }

        override fun onReceivedHttpAuthRequest(
            view: WebView,
            handler: HttpAuthHandler,
            host: String,
            realm: String,
        ) {
            handler.cancel()
            notice("HTTP password sign-in is not supported")
        }

        override fun onReceivedClientCertRequest(view: WebView, request: ClientCertRequest) =
            request.cancel()

        @TargetApi(Build.VERSION_CODES.O)
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            // A dead WebView must be thrown away. The page is loaded again only
            // on request, so that a page that crashes cannot loop.
            if (tab.web !== view) return true
            destroy(view)
            if (tab !in tabs) return true
            tab.web = createWebView()
            configure(tab)
            tab.lost = true
            tab.loading = false
            tab.error = "The page stopped responding"
            place()
            changed()
            return true
        }
    }

    private fun chrome(tab: Tab) = object : WebChromeClient() {
        override fun onProgressChanged(view: WebView, newProgress: Int) {
            tab.progress = newProgress
            if (newProgress == 100) tab.loading = false
            changed()
        }

        override fun onReceivedTitle(view: WebView, title: String?) {
            tab.title = title.orEmpty()
            changed()
        }

        override fun onCreateWindow(
            view: WebView,
            isDialog: Boolean,
            isUserGesture: Boolean,
            resultMsg: Message,
        ): Boolean {
            if (tabs.size >= MAX_TABS) {
                notice("Too many tabs are open")
                return false
            }
            val popup = add()
            (resultMsg.obj as WebView.WebViewTransport).webView = popup.web
            resultMsg.sendToTarget()
            activate(popup)
            return true
        }

        override fun onCloseWindow(window: WebView) {
            // Not from inside a callback of the WebView that gets destroyed.
            Handler(Looper.getMainLooper()).post {
                tabs.firstOrNull { it.web === window }?.let { close(it.id) }
            }
        }

        // false lets the WebView show its own dialog.
        private fun dialog(type: String, message: String?, result: JsResult): Boolean {
            if (userSees(tab)) return false
            // Leaving is what was asked for; everything else is dismissed.
            if (type == "beforeunload") result.confirm() else result.cancel()
            emit("dialog", mapOf("type" to type, "message" to message.orEmpty().take(500)))
            return true
        }

        override fun onJsAlert(view: WebView, url: String, message: String?, result: JsResult) =
            dialog("alert", message, result)

        override fun onJsConfirm(view: WebView, url: String, message: String?, result: JsResult) =
            dialog("confirm", message, result)

        override fun onJsPrompt(
            view: WebView,
            url: String,
            message: String?,
            defaultValue: String?,
            result: JsPromptResult,
        ) = dialog("prompt", message, result)

        override fun onJsBeforeUnload(view: WebView, url: String, message: String?, result: JsResult) =
            dialog("beforeunload", message, result)

        override fun onPermissionRequest(request: PermissionRequest) = request.deny()

        override fun onGeolocationPermissionsShowPrompt(
            origin: String,
            callback: GeolocationPermissions.Callback,
        ) = callback.invoke(origin, false, false)

        override fun onShowFileChooser(
            view: WebView,
            callback: ValueCallback<Array<Uri>>,
            params: FileChooserParams,
        ): Boolean {
            if (!userSees(tab)) {
                callback.onReceiveValue(null)
                return true
            }
            answerChooser(null)
            chooser = callback
            val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
                type = "*/*"
                addCategory(Intent.CATEGORY_OPENABLE)
                val types = params.acceptTypes.filter { it.contains('/') }
                if (types.isNotEmpty()) putExtra(Intent.EXTRA_MIME_TYPES, types.toTypedArray())
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, params.mode == FileChooserParams.MODE_OPEN_MULTIPLE)
            }
            try {
                emit("chooser", mapOf("open" to true))
                @Suppress("DEPRECATION")
                activity.startActivityForResult(intent, CHOOSER_REQUEST)
            } catch (_: ActivityNotFoundException) {
                answerChooser(null)
            }
            return true
        }
    }

    // ------------------------------------------------------------ file chooser

    fun onChosen(resultCode: Int, data: Intent?) {
        if (chooser == null) return
        val clip = data?.clipData
        val picked = when {
            resultCode != Activity.RESULT_OK || data == null -> emptyList()
            clip != null -> (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
            else -> listOfNotNull(data.data)
        }
        // A file: address from another app could point into our own storage.
        val safe = picked.filter { it.scheme == "content" && it.authority?.startsWith(activity.packageName) != true }
        answerChooser(safe.toTypedArray().takeIf { it.isNotEmpty() })
    }

    private fun answerChooser(files: Array<Uri>?) {
        val asked = chooser ?: return
        chooser = null
        asked.onReceiveValue(files)
        emit("chooser", mapOf("open" to false))
    }

    companion object {
        /** Per process: a second activity must not delete a profile in use. */
        private var webViewUsed = false
        private const val MAX_TABS = 12
        const val CHOOSER_REQUEST = 4211
        private const val MATCH = FrameLayout.LayoutParams.MATCH_PARENT
    }
}
