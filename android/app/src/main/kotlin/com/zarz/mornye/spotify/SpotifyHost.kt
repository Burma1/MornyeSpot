// Spotify through the official Web Player in a WebView. DRM stays with Widevine.
// Approach and WebView handling informed by Revera / Myspoti (GPL-3.0), see NOTICE.
package com.zarz.mornye.spotify

import android.annotation.SuppressLint
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.UserAgentMetadata
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.lang.ref.WeakReference

/**
 * Keeps running as if on screen: the page must not stall in the background, nor
 * stop when the activity goes away while music plays.
 */
private class AwakeWebView(context: Context) : WebView(context) {
    private var detachHeld = false

    // As Revera: Chromium is told the page is on screen whatever its window does.
    override fun getVisibility(): Int = View.VISIBLE

    override fun getWindowVisibility(): Int = View.VISIBLE

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, View.VISIBLE)
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(View.VISIBLE)
    }

    @SuppressLint("MissingSuperCall") // held back until release()
    override fun onDetachedFromWindow() {
        detachHeld = true
    }

    override fun onAttachedToWindow() {
        release()
        super.onAttachedToWindow()
    }

    override fun destroy() {
        release()
        super.destroy()
    }

    private fun release() {
        if (!detachHeld) return
        detachHeld = false
        super.onDetachedFromWindow()
    }
}

@SuppressLint("StaticFieldLeak") // application context; the activity is weak
object SpotifyHost {
    private const val ORIGIN = "https://open.spotify.com"
    private const val PREFS = "spotify_cache"
    private val main = Handler(Looper.getMainLooper())
    private var app: Context? = null
    private var activity = WeakReference<Activity>(null)
    private var channel: MethodChannel? = null
    private var web: WebView? = null
    private var pageReady = false
    private val waiting = mutableListOf<String>()
    private val pending = mutableMapOf<Int, MethodChannel.Result>()
    private var nextId = 0

    fun attach(host: Activity, messenger: BinaryMessenger) {
        activity = WeakReference(host)
        if (app == null) {
            val context = host.applicationContext
            app = context
            val noisy = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    script("pause()")
                }
            }
            val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(noisy, filter)
            }
        }
        channel = MethodChannel(messenger, "com.zarz.mornye/spotify").also {
            it.setMethodCallHandler(::onCall)
        }
        host.window.decorView.post { mount() }
    }

    /** The activity is going away: take the page out of its window so it lives on. */
    fun detach(host: Activity) {
        val view = web ?: return
        val root = host.findViewById<ViewGroup>(android.R.id.content) ?: return
        if (view.parent !== root) return
        // Nothing may start it again by itself from here on.
        lastPlayer = null
        script("pause()")
        root.removeView(view)
        log("activity destroyed, web player kept")
    }

    fun loggedIn(): Boolean =
        CookieManager.getInstance().getCookie(ORIGIN)?.contains("sp_dc=") == true

    private fun onCall(call: MethodCall, result: MethodChannel.Result) {
        val context = app ?: return result.error("unavailable", "Нет контекста", null)
        try {
            when (call.method) {
                "isLoggedIn" -> return result.success(loggedIn())
                "login" -> context.startActivity(
                    Intent(context, SpotifyLoginActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
                "logout" -> logout()
                "open" -> {
                    val cache = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                    if (loggedIn()) {
                        listOf("home", "library").forEach { kind ->
                            cache.getString(kind, null)?.let { emit("shelves", it) }
                        }
                        ensureWeb()
                    }
                }
                "play" -> {
                    val uri = JSONObject.quote(call.argument<String>("uri") ?: "")
                    val position = (call.argument<Number>("positionMs") ?: 0).toLong()
                    waiting.removeAll { it.startsWith("play(") }
                    // An earlier song still waiting for its new page is called off.
                    retries.keys.toList().forEach { finish(it, null, null) }
                    return ask(result) { id ->
                        retries[id] = "play($id,$uri,$position,true)"
                        "play($id,$uri,$position)"
                    }
                }
                "like" -> {
                    val uri = JSONObject.quote(call.argument<String>("uri") ?: "")
                    val liked = call.argument<Boolean>("liked") == true
                    return ask(result) { id -> "like($id,$uri,$liked)" }
                }
                "ban" -> {
                    val uri = JSONObject.quote(call.argument<String>("uri") ?: "")
                    val banned = call.argument<Boolean>("banned") == true
                    return ask(result) { id -> "ban($id,$uri,$banned)" }
                }
                "playlist" -> {
                    val uri = JSONObject.quote(call.argument<String>("uri") ?: "")
                    return ask(result) { id -> "playlist($id,$uri)" }
                }
                "likedAll" -> return ask(result) { id -> "likedAll($id)" }
                "diagnose" -> return ask(result) { id -> "diagnose($id)" }
                "pause" -> {
                    lastPlayer = null
                    waiting.removeAll { it.startsWith("play(") }
                    script("pause()")
                    // A start still on its way was called off, which is no error.
                    pending.keys.toList().forEach { finish(it, null, null) }
                }
                "seek" -> script("seek(${(call.argument<Number>("ms") ?: 0).toLong()})")
                "browse" -> command("browse(${JSONObject.quote(call.argument<String>("path") ?: "/")})")
                "search" -> command("search(${JSONObject.quote(call.argument<String>("query") ?: "")})")
                "reload" -> {
                    pageReady = false
                    ensureWeb().loadUrl(ORIGIN)
                }
                else -> return result.notImplemented()
            }
            result.success(null)
        } catch (e: Exception) {
            result.error("spotify", e.message, null)
        }
    }

    /** A bridge call whose answer arrives later as a "result" message. */
    private fun ask(result: MethodChannel.Result, js: (Int) -> String) {
        if (!loggedIn()) {
            result.error("spotify", "Войдите в Spotify", null)
            return
        }
        val id = ++nextId
        pending[id] = result
        try {
            command(js(id))
        } catch (e: Exception) {
            finish(id, e.message, null)
            return
        }
        main.postDelayed({ finish(id, "Spotify не ответил за 60 секунд", null) }, 60_000)
    }

    /** The same play again, per request, should the page stall on it. */
    private val retries = HashMap<Int, String>()

    /** Loads a new page for a stalled song, once. */
    private fun retryStalled(id: Int, error: String?): Boolean {
        if (error?.contains("stalled") != true) return false
        val js = retries.remove(id) ?: return false
        val view = web ?: return false
        log("request $id stalled, reloading the web player")
        pageReady = false
        waiting.add(js)
        view.loadUrl(ORIGIN)
        return true
    }

    private fun finish(id: Int, error: String?, value: String?) {
        retries.remove(id)
        val result = pending.remove(id) ?: return
        log("request $id: ${error ?: "ok"}")
        if (error == null) result.success(value) else result.error("spotify", error, null)
    }

    /** Runs a bridge call on a page that already exists. */
    private fun script(js: String) {
        web?.evaluateJavascript("window.__mornye && window.__mornye.$js", null)
    }

    /** Runs a bridge call, loading the page first if need be. */
    private fun command(js: String) {
        if (!loggedIn()) return
        ensureWeb()
        if (pageReady) script(js) else waiting.add(js)
    }

    fun onLoggedIn() {
        CookieManager.getInstance().flush()
        destroy()
        ensureWeb()
        emit("login", "true")
    }

    private fun logout() {
        destroy()
        CookieManager.getInstance().removeAllCookies(null)
        CookieManager.getInstance().flush()
        WebStorage.getInstance().deleteAllData()
        app?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)?.edit()?.clear()?.apply()
        emit("login", "false")
    }

    private var lastPlayer: JSONObject? = null
    private var recoveredAt = 0L

    /** Starts the song again in a new page if the old one's process was killed while it played. */
    private fun recover(crashed: Boolean) {
        val state = lastPlayer
        destroy()
        // Swiped away: load a fresh page now, so that Play in the shade starts at once.
        if (activity.get()?.isDestroyed != false) {
            log("web player process gone after the app closed, preparing a new one")
            main.postDelayed({ if (loggedIn()) ensureWeb() }, 500)
            return
        }
        log("web player process gone, crashed=$crashed, playing=${state?.optBoolean("playing")}")
        val now = android.os.SystemClock.elapsedRealtime()
        // Once in half a minute: a page that keeps dying must not loop.
        if (state?.optBoolean("playing") != true || (recoveredAt != 0L && now - recoveredAt < 30_000)) {
            emit("error", JSONObject.quote("Веб-плеер перезапущен. Повторите действие."))
            return
        }
        // The app was swiped away: the song stays where it was.
        if (activity.get()?.isDestroyed != false) return
        recoveredAt = now
        main.postDelayed({
            try {
                command("play(0,${JSONObject.quote(state.getString("uri"))},${state.optLong("positionMs")})")
            } catch (e: Exception) {
                log("recovery failed: ${e.message}")
            }
        }, 500)
    }

    private fun destroy() {
        web?.let { (it.parent as? ViewGroup)?.removeView(it) }
        web?.destroy()
        web = null
        pageReady = false
        waiting.clear()
        pending.keys.toList().forEach { finish(it, "Веб-плеер остановлен", null) }
    }

    /** A WebView that is in no window plays no media: keep it in the activity's, off screen. */
    private fun mount() {
        val view = web ?: return
        val root = activity.get()?.findViewById<ViewGroup>(android.R.id.content) ?: return
        if (view.parent === root) return
        (view.parent as? ViewGroup)?.removeView(view)
        val density = view.resources.displayMetrics.density
        val width = (1280 * density).toInt()
        root.addView(view, 0, ViewGroup.LayoutParams(width, (800 * density).toInt()))
        view.translationX = width * 2f
        view.isFocusable = false
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }

    private fun desktop(settings: WebSettings, context: Context) {
        val version = Regex("Chrome/([\\d.]+)")
            .find(WebSettings.getDefaultUserAgent(context))?.groupValues?.get(1) ?: "140.0.0.0"
        val major = version.substringBefore('.')
        settings.userAgentString = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/$major.0.0.0 Safari/537.36"
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.USER_AGENT_METADATA)) return
        val brands = listOf("Chromium", "Google Chrome").map {
            UserAgentMetadata.BrandVersion.Builder()
                .setBrand(it).setMajorVersion(major).setFullVersion(version).build()
        }
        WebSettingsCompat.setUserAgentMetadata(
            settings,
            UserAgentMetadata.Builder()
                .setBrandVersionList(brands).setFullVersion(version)
                .setPlatform("Linux").setPlatformVersion("6.8.0")
                .setArchitecture("x86").setBitness(64)
                .setMobile(false).setModel("").setWow64(false)
                .build(),
        )
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun ensureWeb(): WebView {
        web?.let { return it }
        val context = checkNotNull(app)
        check(
            WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT) &&
                WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER),
        ) { "Обновите Android System WebView" }
        val view = AwakeWebView(context)
        view.settings.javaScriptEnabled = true
        view.settings.domStorageEnabled = true
        view.settings.mediaPlaybackRequiresUserGesture = false
        view.settings.useWideViewPort = true
        desktop(view.settings, context)
        // The page is never seen: skipping its pictures makes Home arrive sooner.
        view.settings.blockNetworkImage = true
        // As Revera does: no X-Requested-With, which no desktop browser sends.
        if (WebViewFeature.isFeatureSupported(WebViewFeature.REQUESTED_WITH_HEADER_ALLOW_LIST)) {
            WebSettingsCompat.setRequestedWithHeaderOriginAllowList(view.settings, emptySet())
        } else {
            log("X-Requested-With cannot be turned off on this WebView")
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            view.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, false)
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, true)
        WebViewCompat.addWebMessageListener(view, "MornyeNative", setOf(ORIGIN)) { _, message, _, isMainFrame, _ ->
            val data = message.data
            if (isMainFrame && data != null) onPage(data)
        }
        val script = context.assets.open("spotify_bridge.js").bufferedReader().use { it.readText() }
        WebViewCompat.addDocumentStartJavaScript(view, script, setOf(ORIGIN))
        view.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: android.webkit.ConsoleMessage): Boolean {
                if (message.messageLevel() == android.webkit.ConsoleMessage.MessageLevel.ERROR) {
                    log("console: ${message.message().take(300)}")
                }
                return true
            }

            override fun onPermissionRequest(request: PermissionRequest) {
                val drm = PermissionRequest.RESOURCE_PROTECTED_MEDIA_ID
                if (request.origin.host == "open.spotify.com" && drm in request.resources) {
                    request.grant(arrayOf(drm))
                } else {
                    request.deny()
                }
            }
        }
        view.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView, url: String) {
                if (Uri.parse(url).host != "open.spotify.com") return
                main.postDelayed({
                    if (web !== view) return@postDelayed
                    pageReady = true
                    log("page ready")
                    val queued = waiting.toList()
                    waiting.clear()
                    queued.forEach { script(it) }
                }, 1000)
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (web === view) recover(detail.didCrash())
                return true
            }
        }
        val density = context.resources.displayMetrics.density
        view.measure(
            View.MeasureSpec.makeMeasureSpec((1280 * density).toInt(), View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec((800 * density).toInt(), View.MeasureSpec.EXACTLY),
        )
        view.layout(0, 0, view.measuredWidth, view.measuredHeight)
        web = view
        mount()
        view.loadUrl(ORIGIN)
        return view
    }

    private fun onPage(raw: String) {
        try {
            val message = JSONObject(raw)
            when (message.getString("type")) {
                "result" -> {
                    val data = message.getJSONObject("data")
                    val id = data.getInt("id")
                    val error = if (data.has("error")) data.getString("error") else null
                    if (!retryStalled(id, error)) {
                        finish(id, error, if (data.has("value")) data.getString("value") else null)
                    }
                }
                "shelves" -> {
                    val data = message.getJSONObject("data")
                    val kind = data.getString("kind")
                    if (kind != "search") {
                        app?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                            ?.edit()?.putString(kind, data.toString())?.apply()
                    }
                    emit("shelves", data.toString())
                }
                "collection" -> emit("collection", message.getJSONObject("data").toString())
                "relay" -> relay(message.getJSONObject("data"))
                "log" -> log(message.getString("data"))
                "player" -> {
                    val state = message.getJSONObject("data")
                    lastPlayer = state
                    emit("player", state.toString())
                }
            }
        } catch (_: org.json.JSONException) {
            // A message the bridge did not write.
        }
    }

    private val network = java.util.concurrent.Executors.newFixedThreadPool(4)

    /** Sends a playback request of the page without the WebView's X-Requested-With. */
    private fun relay(data: JSONObject) {
        val view = web ?: return
        val id = data.getInt("id")
        val agent = view.settings.userAgentString
        network.execute {
            var reply = "$id,0"
            try {
                val url = java.net.URL(data.getString("url"))
                require(url.protocol == "https" && url.host.endsWith(".spotify.com"))
                val connection = url.openConnection() as java.net.HttpURLConnection
                connection.requestMethod = data.getString("method")
                connection.connectTimeout = 10_000
                connection.readTimeout = 10_000
                connection.instanceFollowRedirects = false
                connection.setRequestProperty("User-Agent", agent)
                connection.setRequestProperty("Origin", ORIGIN)
                connection.setRequestProperty("Referer", "$ORIGIN/")
                CookieManager.getInstance().getCookie(url.toString())
                    ?.let { connection.setRequestProperty("Cookie", it) }
                val headers = data.getJSONObject("headers")
                headers.keys().forEach { connection.setRequestProperty(it, headers.getString(it)) }
                val body = android.util.Base64.decode(data.getString("body"), android.util.Base64.DEFAULT)
                if (body.isNotEmpty()) {
                    connection.doOutput = true
                    connection.outputStream.use { it.write(body) }
                }
                val status = connection.responseCode
                val stream = if (status >= 400) connection.errorStream else connection.inputStream
                val answer = stream?.use { it.readBytes() } ?: ByteArray(0)
                val type = JSONObject().put("content-type", connection.contentType ?: "application/json")
                val encoded = android.util.Base64.encodeToString(answer, android.util.Base64.NO_WRAP)
                reply = "$id,$status,$type,${JSONObject.quote(encoded)}"
            } catch (e: Exception) {
                log("relay failed: ${e.javaClass.simpleName}: ${e.message}")
            }
            main.post { if (web === view) script("relayed($reply)") }
        }
    }

    private fun log(text: String) = emit("log", JSONObject.quote(text))

    private fun emit(method: String, json: String) {
        main.post { channel?.invokeMethod(method, json) }
    }
}
