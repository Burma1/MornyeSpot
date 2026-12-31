// Spotify through the official Web Player in a WebView. DRM stays with Widevine.
// Approach informed by Revera / Myspoti (GPL-3.0), see NOTICE.
package com.zarz.mornye.spotify

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.View
import android.webkit.CookieManager
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/** Keeps running as if visible, so the page does not stall in the background. */
private class AwakeWebView(context: Context) : WebView(context) {
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(View.VISIBLE)
    }
}

data class SpotifyTrack(
    val title: String,
    val artist: String,
    val image: String?,
    val playing: Boolean,
    val positionMs: Long,
    val durationMs: Long,
)

@SuppressLint("StaticFieldLeak") // holds the application context only
object SpotifyHost {
    private const val ORIGIN = "https://open.spotify.com"
    private val main = Handler(Looper.getMainLooper())
    private var app: Context? = null
    private var channel: MethodChannel? = null
    private var web: WebView? = null
    private var pageReady = false
    private val waiting = mutableListOf<String>()
    private val shelves = mutableMapOf<String, String>()
    private var lastState: String? = null

    var track: SpotifyTrack? = null
        private set

    fun attach(context: Context, messenger: BinaryMessenger) {
        app = context.applicationContext
        channel = MethodChannel(messenger, "com.zarz.mornye/spotify").also {
            it.setMethodCallHandler(::onCall)
        }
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
                "open" -> if (loggedIn()) {
                    ensureWeb()
                    shelves.values.forEach { emit("shelves", it) }
                    lastState?.let { emit("state", it) }
                }
                "play" -> command("play(${JSONObject.quote(call.argument<String>("uri") ?: "")})")
                "search" -> command("search(${JSONObject.quote(call.argument<String>("query") ?: "")})")
                "resume" -> command("resume()")
                "pause" -> pause()
                "next" -> command("next()")
                "previous" -> command("previous()")
                "seek" -> command("seek(${(call.argument<Number>("ms") ?: 0).toLong()})")
                "reload" -> {
                    shelves.clear()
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

    /** Runs a bridge call, after the page has loaded. */
    fun command(js: String) {
        if (!loggedIn()) return
        val view = ensureWeb()
        if (pageReady) {
            view.evaluateJavascript("window.__mornye && window.__mornye.$js", null)
        } else {
            waiting.clear() // only the latest wish matters
            waiting.add(js)
        }
    }

    /** Pauses without loading the player for it. */
    fun pause() {
        waiting.clear()
        web?.evaluateJavascript("window.__mornye && window.__mornye.pause()", null)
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
        emit("login", "false")
    }

    private fun destroy() {
        web?.destroy()
        web = null
        pageReady = false
        waiting.clear()
        shelves.clear()
        lastState = null
        track = null
        app?.let { it.stopService(Intent(it, SpotifyService::class.java)) }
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
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            useWideViewPort = true
            val chrome = Regex("Chrome/(\\d+)")
                .find(WebSettings.getDefaultUserAgent(context))?.groupValues?.get(1) ?: "140"
            userAgentString = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/$chrome.0.0.0 Safari/537.36"
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, true)
        WebViewCompat.addWebMessageListener(view, "MornyeNative", setOf(ORIGIN)) { _, message, _, isMainFrame, _ ->
            val data = message.data
            if (isMainFrame && data != null) onPage(data)
        }
        val script = context.assets.open("spotify_bridge.js").bufferedReader().use { it.readText() }
        WebViewCompat.addDocumentStartJavaScript(view, script, setOf(ORIGIN))
        view.webChromeClient = object : WebChromeClient() {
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
                    val queued = waiting.toList()
                    waiting.clear()
                    queued.forEach(::command)
                }, 1500)
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                destroy()
                emit("error", JSONObject.quote("Веб-плеер перезапущен. Повторите действие."))
                return true
            }
        }
        // Never on screen: give it a desktop-sized page to lay out.
        val density = context.resources.displayMetrics.density
        val width = (1280 * density).toInt()
        val height = (800 * density).toInt()
        view.measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY),
        )
        view.layout(0, 0, width, height)
        view.loadUrl(ORIGIN)
        web = view
        return view
    }

    private fun onPage(raw: String) {
        try {
            val message = JSONObject(raw)
            when (message.getString("type")) {
                "shelves" -> {
                    val data = message.getJSONObject("data")
                    val text = data.toString()
                    if (data.getString("kind") != "search") shelves[data.getString("kind")] = text
                    emit("shelves", text)
                }
                "state" -> {
                    val data = message.getJSONObject("data")
                    lastState = data.toString()
                    track = SpotifyTrack(
                        data.getString("title"),
                        data.optString("artist"),
                        data.optString("image").takeIf { it.startsWith("https://") },
                        data.getBoolean("playing"),
                        data.optLong("positionMs"),
                        data.optLong("durationMs"),
                    )
                    emit("state", data.toString())
                    app?.let { SpotifyService.update(it) }
                }
                "error" -> emit("error", JSONObject.quote(message.getString("data")))
            }
        } catch (_: org.json.JSONException) {
            // A message the bridge did not write.
        }
    }

    private fun emit(method: String, json: String) {
        main.post { channel?.invokeMethod(method, json) }
    }
}
