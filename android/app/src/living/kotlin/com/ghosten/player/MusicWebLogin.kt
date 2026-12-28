package com.ghosten.player

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
import android.view.WindowManager.LayoutParams.FLAG_SECURE
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.TextView
import android.widget.ProgressBar
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import local.ghosten.trial.TrialLog
import org.json.JSONArray
import java.io.ByteArrayInputStream

/** Visible first-party sign-in. Only this ephemeral WebView visits the website.
 * No JavaScript bridge, external browser, QR generation or caller-provided URL. */
internal class MusicWebLogin(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "living/music-web")
    private val pad = MethodChannel(messenger, "living/music-pad")
    private val main = Handler(Looper.getMainLooper())
    private var current: Visit? = null
    private var clearing = false
    private var terminal = "cancelled"
    private var last = -1L
    private var onClear: (() -> Unit)? = null

    init {
        // No global key dispatch or account fields. This channel is reachable
        // only while the corresponding secure mobile dialog is alive.
        pad.setMethodCallHandler { call, reply ->
            val fields = call.arguments as? List<*>
            val id = (fields?.getOrNull(0) as? Number)?.toLong()
            val phone = current?.takeIf { it.id == id }?.phoneView
            if (fields == null || phone == null) {
                reply.success(false)
                return@setMethodCallHandler
            }
            val a = fields.getOrNull(1) as? Int
            val b = fields.getOrNull(2)
            when (call.method) {
                "show" -> reply.success(a != null && b is ByteArray && phone.offer(a, b))
                "confirm" -> if (a == null || !phone.ask(a) { reply.success(it) }) reply.success(false)
                "end" -> { phone.disconnected(); reply.success(true) }
                else -> reply.success(a != null && b is Int && phone.gesture(call.method, a, b))
            }
        }
        channel.setMethodCallHandler { call, reply ->
            val id = (call.arguments as? Number)?.toLong()
            if (id == null || id <= 0) {
                reply.success(state("error"))
                return@setMethodCallHandler
            }
            val visit = current
            try {
                when (call.method) {
                    "open", "openPhone" -> {
                        if (visit != null || clearing || activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus()) {
                            reply.success(state("error"))
                        } else {
                            val fresh = Visit(id, call.method == "openPhone")
                            current = fresh
                            fresh.start()
                            reply.success(state("open"))
                        }
                    }
                    "poll" -> reply.success(if (visit?.id == id) visit.poll()
                        else state(if (last == id) terminal else "cancelled"))
                    "close" -> {
                        if (visit?.id == id) finish(visit, "cancelled")
                        if (last == id && clearing && onClear == null) {
                            onClear = { reply.success(state("closed")) }
                        } else reply.success(state("closed"))
                    }
                    else -> reply.notImplemented()
                }
            } catch (_: Exception) {
                current?.takeIf { it.id == id }?.let { finish(it, "error") }
                reply.success(state("error"))
            }
        }
    }

    fun pause() { current?.let { finish(it, "cancelled") } }
    fun close() {
        pause()
        pad.setMethodCallHandler(null)
        channel.setMethodCallHandler(null)
    }

    private fun finish(v: Visit, reason: String) {
        if (current !== v) return
        if (v.phoneView == null) v.recordLoad(reason)
        current = null
        last = v.id
        terminal = reason
        clearing = true
        main.removeCallbacksAndMessages(v)
        runCatching { v.phoneView?.close() }
        if (v.phoneView != null) runCatching { pad.invokeMethod("ended", v.id) }
        runCatching { v.dialog.dismiss() }
        // A crashed renderer no longer accepts stopLoading. Always detach and destroy.
        runCatching { v.web.stopLoading() }
        runCatching { v.frame.removeAllViews() }
        runCatching { v.web.destroy() }
        runCatching { v.storage?.deleteAllData() }
        fun cleared() {
            if (!clearing || last != v.id) return
            clearing = false
            val done = onClear
            onClear = null
            done?.invoke()
        }
        val jar = v.jar
        if (jar == null) cleared() else try {
            jar.removeAllCookies { cleared() }
        } catch (_: Exception) {
            cleared()
        }
    }

    private inner class Visit(val id: Long, phone: Boolean) {
        val dialog = Dialog(activity, android.R.style.Theme_Material_NoActionBar_Fullscreen)
        val frame = FrameLayout(activity)
        val web = WebView(activity)
        val phoneView = if (phone) MusicPhoneLogin(activity, dialog, web, frame, ::after) {
            finish(this, it)
        } else null
        var jar: CookieManager? = null
        var storage: WebStorage? = null
        private val cover = FrameLayout(activity)
        private val caption = TextView(activity)
        private val viewport = MusicLoginLayout(activity.resources.displayMetrics.density)
        private val progress = MusicFormProgress()
        private var navigating = false
        private var slow = false
        private var prolonged = false
        private var measuring = false
        private var measureTicket = 0
        private var trustedStart = false
        private val load = MusicPageLoad()
        private var startedAt = 0L
        private fun elapsed() = android.os.SystemClock.uptimeMillis() - startedAt
        private var panel: IntArray? = null
        private var missingFrames = 0
        private var recorded = false
        private var openedPanel = false

        fun recordLoad(reason: String) {
            if (recorded || !navigating) return
            recorded = true
            val ms = elapsed()
            val status = when {
                progress.shown -> "ok"
                reason == "cancelled" -> "cancel"
                else -> "warn"
            }
            // Exactly one summary per navigation. Never include strings from
            // the page, request data, console output, account or document URLs.
            TrialLog.event("music", "auth", status, ms, load.snapshot(ms))
        }

        private fun after(ms: Long, action: () -> Unit) {
            main.postAtTime({ if (current === this) action() }, this, android.os.SystemClock.uptimeMillis() + ms)
        }

        @SuppressLint("SetJavaScriptEnabled")
        fun start() {
            // Profile must be bound before any call that initializes the WebView.
            if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                WebViewCompat.setProfile(web, "LivingMusicSignIn")
                val profile = WebViewCompat.getProfile(web)
                jar = profile.cookieManager
                storage = profile.webStorage
            } else {
                // LoginScope prevents any overlap with the temporary Quark view.
                jar = CookieManager.getInstance()
                storage = WebStorage.getInstance()
            }
            val cookies = checkNotNull(jar)
            cookies.setAcceptThirdPartyCookies(web, false)
            storage?.deleteAllData()
            web.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                mediaPlaybackRequiresUserGesture = true
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                cacheMode = WebSettings.LOAD_NO_CACHE
                setSupportZoom(false)
                // One desktop CSS viewport even on the TCL 320 dpi display. The
                // native crop is enlarged only after page layout has settled.
                useWideViewPort = false
                loadWithOverviewMode = false
                textZoom = 100
                // Only QR needs a desktop viewport. Phone uses the native WebView identity.
                if (phoneView == null) {
                    val engine = Regex("Chrome/[0-9.]+").find(userAgentString)?.value.orEmpty()
                    userAgentString = "Mozilla/5.0 (X11; Linux armv7l) AppleWebKit/537.36 (KHTML, like Gecko) $engine Safari/537.36 GhostenTV/3.15"
                }
            }
            // The default zoom uses Android's device scale. Forcing 100% here
            // makes DOM bounds and physical WebView bounds disagree on TVs.
            web.setInitialScale(0)
            web.isVerticalScrollBarEnabled = false
            web.isHorizontalScrollBarEnabled = false
            if (phoneView == null) {
                web.isFocusable = false
                web.isFocusableInTouchMode = false
                web.setOnTouchListener { _, _ -> true }
            }
            web.isSaveEnabled = false
            if (android.os.Build.VERSION.SDK_INT >= 26) {
                web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            }
            // The user asked only for sign-in. This page is a quiet host for
            // the official top bar. Never dispatch a download or an app link.
            web.setDownloadListener { _, _, _, _, _ -> }
            // Keep the renderer attached and visible from the first navigation.
            // A separate opaque view covers startup, never the document's visibility.
            web.webChromeClient = object : WebChromeClient() {
                override fun onConsoleMessage(message: ConsoleMessage?) = true
                override fun onProgressChanged(view: WebView, newProgress: Int) {
                    if (current === this@Visit && navigating && !progress.shown) {
                        if (phoneView != null) phoneView.progress(newProgress) else load.browser(elapsed(), newProgress)
                    }
                }
            }
            web.webViewClient = object : WebViewClient() {
                private fun allows(uri: Uri, top: Boolean): Boolean {
                    if (phoneView == null) return permitted(uri, top)
                    if (!permitted(uri, false)) return false
                    if (top) return uri.host == "music.163.com" && (uri.path == "/m/login" ||
                        uri.path.orEmpty().startsWith("/m/login/"))
                    return !uri.path.orEmpty().contains("/login/qrcode/", ignoreCase = true)
                }
                override fun shouldOverrideUrlLoading(view: WebView, r: WebResourceRequest) =
                    !allows(r.url, r.isForMainFrame)
                @Deprecated("Android 6")
                override fun shouldOverrideUrlLoading(view: WebView, url: String) =
                    !allows(Uri.parse(url), true)
                override fun shouldInterceptRequest(view: WebView, r: WebResourceRequest): WebResourceResponse? {
                    if (!allows(r.url, r.isForMainFrame)) {
                        return WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(byteArrayOf()))
                    }
                    if (phoneView != null) {
                        if (r.url.path.orEmpty().endsWith(".js", true)) phoneView.script()
                        return null
                    }
                    // Observe only the type of a first-party request. Never read
                    // the challenge, request body, query or response.
                    val firstParty = r.url.host == "music.163.com"
                    val path = r.url.path.orEmpty()
                    when {
                        r.isForMainFrame -> milestone { load.request() }
                        firstParty && path.endsWith("/login/qrcode/unikey") -> formActivity(false)
                        firstParty && path.endsWith("/login/qrcode/client/login") -> formActivity(true)
                        firstParty && path == "/login" -> milestone { load.loginFrame(it) }
                        path.endsWith(".js", true) -> milestone { load.asset(it, true) }
                        path.endsWith(".css", true) -> milestone { load.asset(it, false) }
                    }
                    return null
                }
                override fun onPageStarted(view: WebView, url: String, favicon: android.graphics.Bitmap?) {
                    if (current !== this@Visit) return
                    if (phoneView != null) {
                        if (!allows(Uri.parse(url), true)) finish(this@Visit, "secure_error")
                        else phoneView.navigation()
                        return
                    }
                    trustedStart = permitted(Uri.parse(url), true)
                    // A navigation can discard evaluateJavascript's callback.
                    measureTicket++
                    measuring = false
                    load.cancelProbe()
                }
                private fun loginDocument(r: WebResourceRequest) =
                    !r.isForMainFrame && r.method == "GET" && r.url.host == "music.163.com" && r.url.path == "/login"

                private fun noteFailure(r: WebResourceRequest, kind: Int, status: Int = 0) {
                    if (progress.shown || !permitted(r.url, false)) return
                    val path = r.url.path.orEmpty()
                    when {
                        loginDocument(r) -> load.resourceFailure(kind, status)
                        path.endsWith(".js", true) || path.endsWith(".css", true) ->
                            load.resourceFailure(kind + 3, status)
                    }
                }

                override fun onReceivedError(view: WebView, r: WebResourceRequest, e: android.webkit.WebResourceError) {
                    if (current !== this@Visit) return
                    if (!r.isForMainFrame) {
                        if (phoneView != null) {
                            if (r.url.path.orEmpty().endsWith(".js", true)) phoneView.failure()
                            return
                        }
                        // A navigation can cancel its previous load. An unknown
                        // subresource error alone is not a failed login document.
                        if (e.errorCode !in listOf(ERROR_HOST_LOOKUP, ERROR_CONNECT, ERROR_TIMEOUT,
                                ERROR_IO, ERROR_FAILED_SSL_HANDSHAKE)) return
                        noteFailure(r, if (e.errorCode == ERROR_FAILED_SSL_HANDSHAKE) 2 else 1)
                        if (!loginDocument(r) || progress.shown) return
                    }
                    finish(this@Visit, when (e.errorCode) {
                        ERROR_HOST_LOOKUP, ERROR_CONNECT, ERROR_TIMEOUT -> "connect_error"
                        ERROR_FAILED_SSL_HANDSHAKE -> "secure_error"
                        else -> "error"
                    })
                }
                override fun onReceivedHttpError(view: WebView, r: WebResourceRequest, response: WebResourceResponse) {
                    if (current !== this@Visit) return
                    val path = r.url.path.orEmpty()
                    if (phoneView != null && !r.isForMainFrame) {
                        if (r.url.path.orEmpty().endsWith(".js", true)) phoneView.failure()
                        return
                    }
                    val login = r.url.host == "music.163.com" &&
                        (path.endsWith("/login/qrcode/unikey") || path.endsWith("/login/qrcode/client/login"))
                    if (!r.isForMainFrame) noteFailure(r, 3, response.statusCode)
                    if (r.isForMainFrame || loginDocument(r) && !progress.shown ||
                        login && response.statusCode in listOf(403, 429)) {
                        finish(this@Visit, when (response.statusCode) {
                            429 -> "busy"
                            403 -> "refused"
                            else -> "error"
                        })
                    }
                }
                override fun onPageCommitVisible(view: WebView, url: String) {
                    if (phoneView == null) documentVisible(url)
                    else if (current === this@Visit && allows(Uri.parse(url), true)) phoneView.committed()
                }
                override fun onPageFinished(view: WebView, url: String) {
                    // Optional hint only. Images or other subframes can block this callback.
                    if (phoneView == null) documentVisible(url)
                    else if (current === this@Visit && allows(Uri.parse(url), true)) phoneView.committed()
                }
                override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
                    finish(this@Visit, "error")
                    return true
                }
            }
            if (phoneView != null) {
                phoneView.show()
                after(300_000) { finish(this, "expired") }
                return clearAndNavigate(cookies)
            }
            val root = FrameLayout(activity).apply { setBackgroundColor(Color.rgb(16, 18, 23)) }
            val dp = activity.resources.displayMetrics.density
            cover.setBackgroundColor(Color.rgb(16, 18, 23))
            val spinner = ProgressBar(activity, null, android.R.attr.progressBarStyleSmall)
            val size = (30 * dp).toInt()
            cover.addView(spinner, FrameLayout.LayoutParams(size, size, Gravity.CENTER).apply {
                bottomMargin = (25 * dp).toInt()
            })
            caption.apply {
                text = "正在连接网易云音乐…"
                gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
                textSize = 18f
                setPadding(0, (52 * dp).toInt(), 0, 0)
            }
            cover.addView(caption, MATCH_PARENT, MATCH_PARENT)
            frame.addView(web, FrameLayout.LayoutParams(viewport.width, viewport.height))
            root.addView(frame, FrameLayout.LayoutParams(viewport.width, viewport.height, Gravity.CENTER))
            root.addView(cover, MATCH_PARENT, MATCH_PARENT)
            root.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> position() }
            dialog.setContentView(root)
            dialog.setOnCancelListener { finish(this, "cancelled") }
            dialog.window?.apply {
                // Keep remote input in Flutter. A focusable dialog emits inactive
                // and would immediately cancel its own login on this TV.
                addFlags(FLAG_SECURE or FLAG_NOT_FOCUSABLE)
                setBackgroundDrawable(ColorDrawable(Color.BLACK))
            }
            dialog.show()
            dialog.window?.setLayout(MATCH_PARENT, MATCH_PARENT)
            after(MusicPageLoad.VISIT_LIMIT_MS) { finish(this, "expired") }
            after(7500) {
                slow = true
                updateCaption()
            }
            after(25000) {
                if (!progress.shown) {
                    prolonged = true
                    // Avoid a continuously invalidating progress drawable on
                    // the TV when the website is still initialising.
                    spinner.visibility = View.GONE
                    caption.setPadding(0, 0, 0, 0)
                    showElapsed()
                }
            }
            // A cookie-store callback can itself stall. Never treat it as page progress.
            clearAndNavigate(cookies)
        }

        private fun clearAndNavigate(cookies: CookieManager) {
            after(10000) { if (!navigating) finish(this, "error") }
            cookies.removeAllCookies {
                if (current !== this) return@removeAllCookies
                try {
                    if (cookies.hasCookies()) return@removeAllCookies finish(this, "error")
                    startedAt = android.os.SystemClock.uptimeMillis()
                    navigating = true
                    if (phoneView != null) {
                        phoneView.load()
                        return@removeAllCookies
                    }
                    web.loadUrl(ENTRY)
                    watchLoad()
                    after(300) { probeUntilReady() }
                } catch (_: Exception) {
                    finish(this, "error")
                }
            }
        }

        private fun watchLoad() {
            if (current !== this || progress.shown) return
            val wait = load.remaining(elapsed())
            if (wait == 0L) finish(this, load.failure)
            else after(wait) { watchLoad() }
        }

        private fun showElapsed() {
            if (progress.shown || !navigating) return
            updateCaption()
            after(1000) { showElapsed() }
        }

        private fun startScan(ms: Long) {
            if (load.startScan(ms)) after(MusicPageLoad.SCAN_MS) { finish(this, "expired") }
        }

        private fun updateCaption() {
            if (progress.shown) return
            val hint = when (load.stage(progress)) {
                "document", "connecting" -> "正在连接网易云音乐"
                "preparing" -> "正在获取二维码"
                "scripts", "login_frame" -> if (prolonged) "扫码页加载较慢" else "正在加载扫码页"
                else -> "正在加载扫码页"
            }
            val seconds = elapsed().coerceAtLeast(0L) / 1000L
            val next = when {
                prolonged -> "$hint  ${seconds / 60}:${(seconds % 60).toString().padStart(2, '0')}\n按返回可取消"
                slow -> "$hint，按返回可取消"
                else -> "$hint…"
            }
            if (caption.text != next) caption.text = next
        }

        // WebView request callbacks run off the main thread. Only the milestone,
        // never the request or its URI, crosses over to the UI thread.
        private fun milestone(mark: (Long) -> Unit) {
            main.post {
                if (current !== this || !navigating || progress.shown) return@post
                mark(elapsed())
                updateCaption()
            }
        }

        private fun formActivity(check: Boolean) = milestone { ms ->
            if (check) {
                load.poll(ms)
                progress.checked()
            } else {
                startScan(ms)
                load.challenge(ms)
                progress.formRequested()
            }
            revealOriginalIfNeeded()
        }

        private fun revealOriginalIfNeeded() {
            if (!progress.original || cover.visibility == View.GONE) return
            val page = web.url ?: return
            if (!permitted(Uri.parse(page), true)) return
            // This same sign-in page has started its own polling cycle. Keep
            // it usable even if a site redesign defeats the optional crop.
            position()
            cover.visibility = View.GONE
            recordLoad("original")
        }

        private fun documentVisible(url: String) {
            if (current !== this || !permitted(Uri.parse(url), true) || progress.measured) return
            load.commit(elapsed())
            progress.committed()
            updateCaption()
            revealOriginalIfNeeded()
            measureForm()
        }

        private fun probeUntilReady() {
            measureForm()
            // Don't keep queueing script evaluations on a busy TV renderer.
            val interval = when {
                progress.shown -> 900L
                progress.state == "preparing" -> 300L
                else -> 700L
            }
            if (current === this) after(interval) { probeUntilReady() }
        }

        private fun position() {
            val parent = frame.parent as? View ?: return
            if (parent.width == 0 || parent.height == 0) return
            val bounds = panel ?: intArrayOf(0, 0, viewport.width, viewport.height)
            val scale = minOf(parent.width * .94f / bounds[2], parent.height * .89f / bounds[3])
            web.translationX = -bounds[0].toFloat()
            web.translationY = -bounds[1].toFloat()
            val layout = frame.layoutParams
            if (layout.width != bounds[2] || layout.height != bounds[3]) {
                layout.width = bounds[2]
                layout.height = bounds[3]
                frame.layoutParams = layout
            }
            frame.scaleX = scale
            frame.scaleY = scale
        }

        // Activate only the visible top-bar entry corresponding to Add account.
        // Never click anything in the actual dialog. Consume the action before
        // dispatch, even if a navigation discards the JavaScript result.
        private fun openPanel() {
            if (current !== this || openedPanel || progress.shown || progress.state == "preparing") return
            if (web.url != ENTRY || !trustedStart || !activity.hasWindowFocus()) return
            openedPanel = true
            try {
                web.evaluateJavascript(NAV + "(true)") { opened ->
                    if (current !== this) return@evaluateJavascript
                    TrialLog.event("music", "auth", if (opened == "true") "ok" else "warn",
                        elapsed(), mapOf("scene" to 19))
                    if (opened != "true" && !progress.shown) finish(this, "error")
                }
            } catch (_: Exception) {
                finish(this, "error")
            }
        }

        // Geometry only. Never read canvas data, challenge values or credentials.
        private fun measureForm() {
            if (current !== this || measuring) return
            // WebView can still report about:blank while the approved main
            // navigation is busy. Count the probe, but never use its result
            // without the origin check in FORM and the final URL guard below.
            val page = web.url
            val starting = page.isNullOrEmpty() || page == "about:blank"
            if (starting) {
                if (!trustedStart) return
            } else if (!permitted(Uri.parse(page.orEmpty()), true)) return
            measuring = true
            if (!recorded) load.beginProbe(elapsed())
            val ticket = ++measureTicket
            try {
                val lookForEntry = !openedPanel && !progress.shown && progress.state != "preparing"
                web.evaluateJavascript(if (lookForEntry) NAV + "(false)" else FORM) { json ->
                    if (current !== this || ticket != measureTicket) return@evaluateJavascript
                    measuring = false
                    val active = web.url
                    if (active == null || !permitted(Uri.parse(active), true) || (!starting && page != active)) {
                        load.cancelProbe()
                        return@evaluateJavascript
                    }
                    if (lookForEntry) {
                        load.endProbe(elapsed(), 0)
                        if (json == "true") openPanel()
                        return@evaluateJavascript
                    }
                    // Negative values encode only the same-origin login document's
                    // readiness. Avoid repeated JSON exceptions on the loading path.
                    val rect = if (!json.orEmpty().startsWith("[")) null else runCatching {
                        val a = JSONArray(json)
                        if (a.length() != 4) return@runCatching null
                        viewport.toPixels(IntArray(4) { a.getInt(it) })
                    }.getOrNull()
                    if (!recorded) {
                        val phase = when (json) {
                            "-1" -> 1
                            "-2" -> 2
                            "-3" -> 3
                            else -> 0
                        }
                        load.endProbe(elapsed(), phase)
                    }
                    if (rect != null) missingFrames = 0 else missingFrames++
                    if (rect != null || (progress.measured && missingFrames >= 2)) {
                        // Ignore one frame of layout churn. A real confirmation or
                        // challenge must remain visible even when its QR is gone.
                        if (!rect.contentEquals(panel)) {
                            panel = rect
                            position()
                        }
                        startScan(elapsed())
                        progress.located()
                        cover.visibility = View.GONE
                        recordLoad("ready")
                    }
                }
            } catch (_: Exception) {
                finish(this, "error")
            }
        }

        fun poll(): Map<String, Any> {
            if (!navigating) return state("clearing")
            if (phoneView != null) {
                if (!phoneView.visible) return state("phone_loading")
                if (!phoneView.interacted || !dialog.isShowing || !web.hasWindowFocus()) return state("phone_ready")
                val session = grant(jar?.getCookie(ACCOUNT)) ?: return state("phone_ready")
                finish(this, "closed")
                return mapOf("state" to "approved", "session" to session)
            }
            val left = load.scanLeft(elapsed())
            if (left == 0L) {
                finish(this, "expired")
                return state("expired")
            }
            if (!progress.shown && left == null) return state(load.stage(progress))
            val status = if (!progress.shown) load.stage(progress)
                else if (progress.original) "original" else if (panel != null) "ready" else "waiting"
            if (left == null) return state(status)
            val session = if (progress.shown) grant(jar?.getCookie(ACCOUNT)) else null
            if (session != null) {
                finish(this, "closed")
                return mapOf("state" to "approved", "session" to session, "scanMs" to left)
            }
            return mapOf("state" to status, "scanMs" to left)
        }
    }

    companion object {

        private const val ENTRY = "https://music.163.com/#/download"
        private const val ACCOUNT = "https://music.163.com/api/nuser/account/get"
        private val domains = listOf("music.163.com", "music.126.net", "dun.163.com",
            "acstatic-dun.126.net", "cstaticdun.126.net", "urswebzj.nosdn.127.net")
        private val media = Regex("""\.(mp3|aac|flac|m4a|mp4|wav|webm|m3u8|ogg)(?:/|$)|/(song|audio|player|lyric)/.*(url|play)""", RegexOption.IGNORE_CASE)
        private val fields = setOf("MUSIC_U", "__csrf", "MUSIC_A_T", "NMTID", "__remember_me", "__clientId")

        private fun state(value: String) = mapOf("state" to value)

        internal fun permitted(uri: Uri, top: Boolean): Boolean {
            val host = uri.host ?: return false
            if (uri.scheme != "https" || uri.port !in listOf(-1, 443) || uri.userInfo != null) return false
            if (top) return host == "music.163.com" && uri.path.orEmpty() in listOf("", "/", "/login")
            return domains.any { host == it || host.endsWith(".$it") } && !media.containsMatchIn(uri.path.orEmpty())
        }

        internal fun grant(raw: String?): Map<String, String>? {
            val approved = mutableMapOf<String, String>()
            for (part in raw.orEmpty().split(';')) {
                val key = part.substringBefore('=').trim()
                if (key !in fields) continue
                val value = part.substringAfter('=', "")
                if (value.isEmpty() || value.length > 16384 || value.any { it !in '!'..'~' || it == ',' }) continue
                if (approved.put(key, value) != null) return null
            }
            return approved.takeIf { "MUSIC_U" in it && it.values.sumOf { v -> v.length } <= 16384 }
        }

        // No caller-provided scripts or selectors. Never select a QR, a
        // confirmation, a download button or a link in a nested document.
        private const val NAV = """
          (function(open) {
            if (window !== window.top || location.origin !== 'https://music.163.com' ||
                location.pathname !== '/' || location.hash !== '#/download' ||
                document.readyState === 'loading' || !innerWidth ||
                document.querySelector('[role="dialog"]')) return false;
            const nodes = document.querySelectorAll('#g-topbar a[data-action="login"]');
            if (nodes.length !== 1) return false;
            const link = nodes[0];
            if (link.textContent.trim() !== '登录' || link.hasAttribute('target') ||
                link.hasAttribute('download') || link.hasAttribute('onclick')) return false;
            const href = link.getAttribute('href');
            if (href && href !== '#') return false;
            const r = link.getBoundingClientRect();
            if (r.top < 0 || r.bottom > 96 || r.left < innerWidth * .55 ||
                r.right > innerWidth || r.width < 15 || r.width > 110 ||
                r.height < 10 || r.height > 64) return false;
            if (!link.contains(document.elementFromPoint(r.left+r.width/2, r.top+r.height/2))) return false;
            if (open) link.click();
            return true;
          })
        """

        private const val FORM = """
          (function() {
            if (location.origin !== 'https://music.163.com') return null;
            const marker = 'canvas, img[alt*="二维码"]';
            function find(doc, x, y) {
              if (!doc) return null;
              for (const canvas of doc.querySelectorAll(marker)) {
                if (!innerWidth) continue;
                const scale = 1180 / innerWidth;
                if (canvas.tagName === 'IMG' && !canvas.naturalWidth) continue;
                const q = canvas.getBoundingClientRect();
                if (q.width < 80 || q.width > 320 || Math.abs(q.width-q.height) > 4) continue;
                for (let e = canvas.parentElement; e && e !== doc.body; e = e.parentElement) {
                  const r = e.getBoundingClientRect();
                  if (r.width < 440 || r.width > 670 || r.height < 350 || r.height > 550) continue;
                  if (q.left < r.left || q.right > r.right || q.top < r.top || q.bottom > r.bottom) continue;
                  const box = [x+r.left, y+r.top, r.width, r.height].map(n => Math.round(n*scale));
                  if (box[0] >= 0 && box[1] >= 0 && box[0]+box[2] <= 1180 && box[1]+box[3] <= 760)
                    return box;
                }
              }
              return null;
            }
            if (location.hash === '#/download') {
              return find(document.querySelector('[role="dialog"]'), 0, 0);
            }
            let loading = null;
            for (const f of document.querySelectorAll('iframe')) {
              let rect;
              try {
                const child = f.contentDocument;
                if (!child) continue;
                if (child.location && child.location.origin === location.origin &&
                    child.location.pathname === '/login') {
                  loading = child.readyState === 'complete' ? -3 : child.readyState === 'interactive' ? -2 : -1;
                }
                // Avoid synchronous style and layout while the page is still
                // constructing its login UI. Only measure actual candidates.
                if (!child.querySelectorAll(marker).length) continue;
                const b = f.getBoundingClientRect();
                if (!b.width || !b.height) continue;
                rect = find(child, b.left+f.clientLeft, b.top+f.clientTop);
              } catch (_) { continue; }
              if (rect) return rect;
            }
            return find(document, 0, 0) || loading;
          })()
        """
    }
}
