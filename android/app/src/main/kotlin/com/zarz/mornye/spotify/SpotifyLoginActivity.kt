package com.zarz.mornye.spotify

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Bitmap
import android.os.Bundle
import android.webkit.CookieManager
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout

/** Spotify's own sign-in page. The app never sees the password. */
class SpotifyLoginActivity : Activity() {
    private var web: WebView? = null
    private var done = false

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val view = WebView(this)
        view.settings.javaScriptEnabled = true
        view.settings.domStorageEnabled = true
        view.settings.userAgentString =
            view.settings.userAgentString.replace("; wv", "").replace(" Version/4.0", "")
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, true)
        view.webViewClient = object : WebViewClient() {
            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) = checkLogin()
            override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) = checkLogin()
            override fun onPageFinished(view: WebView, url: String) = checkLogin()
        }
        val root = FrameLayout(this)
        root.fitsSystemWindows = true
        root.addView(view)
        setContentView(root)
        web = view
        view.loadUrl("https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")
    }

    private fun checkLogin() {
        if (done || !SpotifyHost.loggedIn()) return
        done = true
        SpotifyHost.onLoggedIn()
        finish()
    }

    override fun onDestroy() {
        web?.destroy()
        web = null
        super.onDestroy()
    }
}
