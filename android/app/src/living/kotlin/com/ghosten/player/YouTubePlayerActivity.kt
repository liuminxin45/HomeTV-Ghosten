package com.ghosten.player

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.widget.ImageView
import android.graphics.drawable.GradientDrawable
import android.graphics.Typeface
import android.view.Gravity
import android.util.TypedValue
import android.widget.FrameLayout
import android.widget.TextView
import android.text.TextUtils
import kotlin.math.roundToInt
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.webkit.*
import androidx.webkit.ProxyConfig
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import org.json.JSONArray
import java.util.concurrent.Executor

/** Private, separate process. No account tokens, custom HTML from IPC or JS bridge. */
class YouTubePlayerActivity : Activity() {
    companion object {
        private var isolated = false
        const val REQUEST = 29069
    }
    private val main = Handler(Looper.getMainLooper())
    private var web: WebView? = null
    private var position = 0
    private var total = 0
    private var verified = false
    private var previous = -1
    private var ended = false
    private var controls = false
    private var silent = false
    private var waiting = 0
    private val covers = mutableMapOf<Int, Bitmap>()
    private var ids = listOf<String>()
    private var titles = listOf<String>()
    private var starts = IntArray(0)
    private val marks = linkedMapOf<Int, Pair<Int, Int>>()
    private var current = 0
    private var cursor = 0
    private var generation = 0
    private var full = false
    private var returnToTop = false
    private var advancePage = false
    private var automatic = false
    private var skipped = 0
    private var autoplayBlocked = false
    private var menuFromFull = false
    private var more = false
    private var choosing = false
    private lateinit var stage: FrameLayout
    private lateinit var rail: FrameLayout
    private var scale = 1f
    private val switch = Runnable { if (!ended && !choosing && current != cursor) load(cursor) }

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        if (Build.VERSION.SDK_INT < 28 || saved != null) return finishWith(-1)
        val port = intent.getIntExtra("port", -1)
        val id = intent.getStringExtra("id") ?: ""
        val start = intent.getIntExtra("start", 0).coerceIn(0, 864000)
        full = intent.getBooleanExtra("full", false)
        more = intent.getBooleanExtra("more", false)
        silent = intent.getBooleanExtra("silent", false)
        if (port !in 1024..65535 || !Regex("[a-zA-Z0-9_-]{11}").matches(id)) return finishWith(-1)
        ids = intent.getStringArrayListExtra("ids").orEmpty().ifEmpty { listOf(id) }
        if (ids.size !in 1..50 || id !in ids || ids.distinct().size != ids.size ||
            ids.any { !Regex("[a-zA-Z0-9_-]{11}").matches(it) }) return finishWith(-1)
        val names = intent.getStringArrayListExtra("titles").orEmpty()
        titles = ids.indices.map { names.getOrNull(it)?.take(160) ?: "YouTube" }
        val times = intent.getIntegerArrayListExtra("starts").orEmpty()
        starts = IntArray(ids.size) { (times.getOrNull(it) ?: 0).coerceIn(0, 864000) }
        val thumbs = intent.getBundleExtra("thumbs")
        for(i in ids.indices) {
            val bytes = thumbs?.getByteArray(i.toString()) ?: continue
            if (bytes.size>49152) continue
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds=true }
            BitmapFactory.decodeByteArray(bytes,0,bytes.size,bounds)
            if (bounds.outWidth in 1..144 && bounds.outHeight in 1..81) {
                BitmapFactory.decodeByteArray(bytes,0,bytes.size)?.let { covers[i]=it }
            }
        }
        current = ids.indexOf(id)
        starts[current] = start
        cursor = current
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
        window.decorView.setBackgroundColor(Color.BLACK)
        try {
            if (!isolated) {
                WebView.setDataDirectorySuffix("youtube_player")
                isolated = true
            }
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE)) return finishWith(-2)
            val rule = ProxyConfig.Builder().addProxyRule("http://127.0.0.1:$port").removeImplicitRules().build()
            main.postDelayed({ if (generation == 0) finishWith(-3) }, 35000)
            ProxyController.getInstance().setProxyOverride(rule, Executor { main.post(it) }) {
                if (!ended && !isFinishing) runCatching { open() }.onFailure { finishWith(-2) }
            }
        } catch (_: Throwable) { finishWith(-2) }
    }

    @Suppress("SetJavaScriptEnabled")
    private fun open() {
        val view = WebView(this)
        web = view
        view.setBackgroundColor(Color.BLACK)
        CookieManager.getInstance().setAcceptCookie(false)
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, false)
        view.settings.apply {
            javaScriptEnabled = true
            allowContentAccess = false
            allowFileAccess = false
            domStorageEnabled = false
            cacheMode = WebSettings.LOAD_NO_CACHE
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            mediaPlaybackRequiresUserGesture = false
            setGeolocationEnabled(false)
            setSupportMultipleWindows(false)
        }
        view.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(message: ConsoleMessage): Boolean = true
            override fun onPermissionRequest(request: PermissionRequest) = request.deny()
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest): Boolean {
                // The enclosing document is local. No launch of a browser or external app.
                return r.isForMainFrame || r.url.scheme != "https"
            }
            override fun onReceivedError(v:WebView, r:WebResourceRequest, e:WebResourceError) {
                if (r.isForMainFrame) finishWith(if (e.errorCode == ERROR_TIMEOUT) -3 else -1)
            }
            override fun onRenderProcessGone(v: WebView, detail: RenderProcessGoneDetail): Boolean {
                finishWith(-2)
                return true
            }
        }
        stage = FrameLayout(this)
        stage.setBackgroundColor(Color.rgb(11,14,20))
        rail = FrameLayout(this)
        stage.addView(rail)
        stage.addView(view)
        setContentView(stage)
        stage.addOnLayoutChangeListener { _, l,t,r,b,ol,ot,oright,ob ->
            if (r-l != oright-ol || b-t != ob-ot) layoutPlayer()
        }
        layoutPlayer()
        view.requestFocus()
        view.setOnLongClickListener { true }
        load(cursor)
    }

    private fun px(n: Int) = (n * scale).roundToInt()

    private fun layoutPlayer() {
        if (ended || !::stage.isInitialized) return
        val width = stage.width.takeIf { it > 0 } ?: resources.displayMetrics.widthPixels
        val height = stage.height.takeIf { it > 0 } ?: resources.displayMetrics.heightPixels
        scale = minOf(width/960f, height/540f)
        web?.layoutParams = if (full) FrameLayout.LayoutParams(-1,-1)
        else FrameLayout.LayoutParams(px(600), (px(600)*9f/16).roundToInt()).apply {
            leftMargin = px(332)
            topMargin = px(82)
        }
        paintList()
    }

    private fun label(textValue:String, x:Int, y:Int, w:Int, h:Int, font:Int, selected:Boolean = false, lines:Int = 1, cover: Bitmap? = null) {
        val value = TextView(this)
        value.text = textValue
        value.setTextSize(TypedValue.COMPLEX_UNIT_PX, px(font).toFloat())
        value.maxLines = lines
        value.ellipsize = TextUtils.TruncateAt.END
        value.setTextColor(if (selected) Color.rgb(10,12,17) else if (font < 15) Color.LTGRAY else Color.WHITE)
        value.typeface = Typeface.DEFAULT_BOLD
        value.gravity = Gravity.CENTER_VERTICAL
        value.setPadding(px(if (cover!=null) 126 else 10),0,px(10),0)
        if (selected) value.background = GradientDrawable().apply {
            setColor(Color.WHITE)
            cornerRadius = px(13).toFloat()
        }
        rail.addView(value, FrameLayout.LayoutParams(px(w),px(h)).apply {leftMargin=px(x);topMargin=px(y)})
        if (cover != null) {
            val poster = ImageView(this)
            poster.setImageBitmap(cover)
            poster.scaleType=ImageView.ScaleType.CENTER_CROP
            poster.background = GradientDrawable().apply { setColor(Color.BLACK); cornerRadius=px(8).toFloat() }
            poster.clipToOutline=true
            rail.addView(poster,FrameLayout.LayoutParams(px(108),px(61)).apply{leftMargin=px(x+8);topMargin=px(y+10)})
        }
    }

    // Siblings of the iframe are outside its bounding box. No overlays,
    // cross-provider thumbnail fetches or account data in the WebView process.
    private fun paintList() {
        if (!::rail.isInitialized) return
        rail.removeAllViews()
        if (full) return
        val heading = when {
            choosing -> "播放列表"
            cursor != current -> "正在切换"
            autoplayBlocked -> "按确定播放"
            !verified -> "正在准备"
            else -> "正在播放"
        }
        label("$heading   ${cursor+1} / ${ids.size}",24,19,300,42,20)
        label(if (choosing) "确定播放    返回收起" else if (ids.size>1) "确定全屏    右键列表" else "确定全屏",
            716,19,218,42,14)
        val first=(cursor-2).coerceIn(0,maxOf(0,ids.size-5))
        for(i in first until minOf(ids.size,first+5)) {
            val cover = if (choosing) null else covers[i]
            val text=if (cover==null) "${i+1}    ${titles[i]}" else titles[i]
            label(text,28,83+(i-first)*88,283,80,15,i==cursor,3,cover)
        }
        label(titles[if (choosing) current else cursor],322,431,610,58,20,lines=2)
        label("YouTube",322,492,260,26,14)
    }

    private fun recordCurrent() {
        if (!verified || position <= 0 || current !in ids.indices) return
        marks.remove(current)
        marks[current] = Pair(position,total)
        starts[current] = if (total>0 && position>=total-2) 0 else position
    }

    private fun load(index: Int, auto: Boolean = false) {
        val view = web ?: return
        if (ended || isFinishing || index !in ids.indices) return
        cancelCenter()
        main.removeCallbacks(switch)
        recordCurrent()
        automatic = auto
        if (!auto) skipped = 0
        autoplayBlocked = false
        current = index
        cursor = index
        controls = false
        choosing = false
        position = 0
        total = 0
        previous = -1
        verified = false
        waiting = 0
        val token = ++generation
        val id = ids[index]
        val start = starts[index]
        paintList()
        main.postDelayed({ if (token == generation && !verified && !ended) finishWith(if (autoplayBlocked) -5 else -3) }, 35000)
        val html = assets.open("ghosten_youtube.html").bufferedReader().use { it.readText() }
            .replace("__VIDEO_ID__", id).replace("__START__", start.toString())
            .replace("const clip =", "window.videoSelection=$token; const clip =")
            .replace("__PROBE__", if (silent) "yes" else "no")
        view.loadDataWithBaseURL("https://$packageName/", html, "text/html", "UTF-8", null)
        main.postDelayed({poll(token)}, 500)
    }

    private fun poll(token:Int) {
        if (ended || token!=generation) return
        web?.evaluateJavascript("window.videoSelection===$token && typeof snapshot==='function'?snapshot():[]") { text ->
            if (ended || token!=generation) return@evaluateJavascript
            val a = runCatching { JSONArray(text) }.getOrNull()
            if (a != null && a.length() == 7) {
                val error = a.optInt(1)
                if (error == -5) {
                    if (!autoplayBlocked) {
                        autoplayBlocked = true
                        full = false
                        layoutPlayer()
                    }
                } else if (error != 0) {
                    if (!choosing && !controls && cursor == current &&
                        TubePlayback.skipRestricted(error, automatic, skipped, current, ids.size)) {
                        skipped++
                        load(current + 1, auto = true)
                        return@evaluateJavascript
                    }
                    return@evaluateJavascript finishWith(error)
                }
                val state = a.optInt(2)
                val p = a.optInt(3)
                if (state == 1 && p >= 0 && a.optInt(5) == 1) {
                    if (silent && a.optInt(6) != 1) return@evaluateJavascript finishWith(-4)
                    if (!verified && previous >= 0 && p - previous in 1..3) {
                        verified = true
                        autoplayBlocked = false
                        skipped = 0
                        paintList()
                    }
                    previous = p
                    if (verified) {
                        position = p
                        total = a.optInt(4).coerceAtLeast(0)
                    }
                }
                waiting = if (state == 3) waiting + 1 else 0
                if (waiting >= 30) return@evaluateJavascript finishWith(-3)
                val length = a.optInt(4).takeIf { it > 0 } ?: total
                when (val action = TubePlayback.end(state, verified, if (p == 0) position else p, length, current, ids.size, cursor,
                    choosing, controls, more)) {
                    TubePlayback.End.NEXT, TubePlayback.End.PAGE, TubePlayback.End.DONE -> {
                        position = length
                        total = length
                        if (action == TubePlayback.End.NEXT) {
                            load(current + 1, auto = true)
                        } else {
                            advancePage = action == TubePlayback.End.PAGE
                            finishWith(0)
                        }
                        return@evaluateJavascript
                    }
                    TubePlayback.End.WAIT, TubePlayback.End.IGNORE -> Unit
                }
            }
            main.postDelayed({poll(token)}, if (verified) 1000L else 500L)
        }
    }

    private fun toggleControls() {
        if (controls) {
            controls = false
            full = menuFromFull
        } else {
            main.removeCallbacks(switch)
            cursor = current
            menuFromFull = full
            controls = true
            full = true
            choosing = false
            web?.requestFocus()
            web?.evaluateJavascript("remote('controls')", null)
        }
        layoutPlayer()
    }

    private var centerKey = -1
    private val holdCenter = Runnable {
        if (centerKey != -1 && !ended && full && !controls && hasWindowFocus()) {
            centerKey = -1
            toggleControls()
        }
    }
    private fun cancelCenter() {
        main.removeCallbacks(holdCenter)
        centerKey = -1
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus) cancelCenter()
        super.onWindowFocusChanged(hasFocus)
    }

    override fun dispatchKeyEvent(e: KeyEvent): Boolean {
        val key = e.keyCode
        val down = e.action==KeyEvent.ACTION_DOWN
        val tap = down && e.repeatCount==0
        if (tap) cancelCenter()
        if (key==KeyEvent.KEYCODE_BACK || key==KeyEvent.KEYCODE_ESCAPE || key==KeyEvent.KEYCODE_BUTTON_B) {
            if (tap) when {
                controls -> toggleControls()
                choosing -> { choosing=false; cursor=current; paintList() }
                full -> { full=false; layoutPlayer() }
                else -> finishWith(0)
            }
            return true
        }
        if (ended) return true
        val ok=key==KeyEvent.KEYCODE_DPAD_CENTER || key==KeyEvent.KEYCODE_ENTER ||
            key==KeyEvent.KEYCODE_NUMPAD_ENTER || key==KeyEvent.KEYCODE_BUTTON_A
        // A press can arrive before the proxy callback creates the WebView.
        // Retain the final target and window mode without starting any direct request.
        if (web == null) {
            if (tap && ok) full=true
            if (down && (key==KeyEvent.KEYCODE_DPAD_UP || key==KeyEvent.KEYCODE_DPAD_DOWN)) {
                full=false
                cursor=(cursor + if(key==KeyEvent.KEYCODE_DPAD_UP) -1 else 1).coerceIn(ids.indices)
            }
            return true
        }
        if (key==KeyEvent.KEYCODE_MENU) {
            if (tap && choosing) {
                choosing = false
                cursor = current
                paintList()
            } else if (tap) toggleControls()
            return true
        }
        if (controls) return super.dispatchKeyEvent(e)
        if (ok && tap && autoplayBlocked && !choosing && cursor == current) {
            web?.evaluateJavascript("remote('play')", null)
            return true
        }
        if (key==KeyEvent.KEYCODE_DPAD_UP || key==KeyEvent.KEYCODE_DPAD_DOWN) {
            if (down) {
                if (!full && !choosing && cursor == 0 && key == KeyEvent.KEYCODE_DPAD_UP) {
                    if (tap) {
                        returnToTop = true
                        finishWith(0)
                    }
                    return true
                }
                if (full) { full=false; layoutPlayer() }
                cursor=(cursor+if(key==KeyEvent.KEYCODE_DPAD_UP) -1 else 1).coerceIn(ids.indices)
                main.removeCallbacks(switch)
                paintList()
                if (!choosing && cursor!=current) main.postDelayed(switch,1000L)
            }
            return true
        }
        if (!full && (ok || key==KeyEvent.KEYCODE_DPAD_RIGHT || key==KeyEvent.KEYCODE_DPAD_LEFT)) {
            if (tap) {
                main.removeCallbacks(switch)
                when {
                    key==KeyEvent.KEYCODE_DPAD_LEFT -> if (choosing) { choosing=false;cursor=current;paintList() } else finishWith(0)
                    choosing && ok -> { choosing=false; if(current!=cursor) load(cursor) else paintList() }
                    choosing -> { cursor=minOf(cursor+5,ids.lastIndex);paintList() }
                    ok -> {
                        full=true
                        layoutPlayer()
                        if (cursor!=current) load(cursor)
                    }
                    cursor!=current -> load(cursor)
                    ids.size==1 -> { full=true;layoutPlayer() }
                    else -> { choosing=true;paintList() }
                }
            }
            return true
        }
        if (ok) {
            if (tap) {
                centerKey = key
                main.postDelayed(holdCenter, 520L)
            } else if (e.action == KeyEvent.ACTION_UP && centerKey == key) {
                cancelCenter()
                if (!e.isCanceled) web?.evaluateJavascript("remote('toggle')",null)
            }
            return true
        }
        val command=when {
            key==KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> "toggle"
            key==KeyEvent.KEYCODE_MEDIA_PLAY -> "play"
            key==KeyEvent.KEYCODE_MEDIA_PAUSE -> "pause"
            key==KeyEvent.KEYCODE_DPAD_LEFT -> "back"
            key==KeyEvent.KEYCODE_DPAD_RIGHT -> "forward"
            else -> return super.dispatchKeyEvent(e)
        }
        if (tap) web?.evaluateJavascript("remote('$command')",null)
        return true
    }

    private fun finishWith(code: Int) {
        if (ended) return
        ended = true
        main.removeCallbacksAndMessages(null)
        recordCurrent()
        val history=marks.flatMap { (index,at)->listOf(index,at.first,at.second) }.toIntArray()
        setResult(RESULT_OK, Intent().putExtra("code", code).putExtra("verified", verified)
            .putExtra("cursor", if (returnToTop) cursor else current)
            .putExtra("advance", advancePage).putExtra("full", full)
            .putExtra("top", returnToTop).putExtra("marks",history)
            .putExtra("position", position).putExtra("duration", total))
        web?.onPause()
        finish()
    }
    override fun onPause() {
        finishWith(0)
        super.onPause()
    }
    override fun onDestroy() {
        main.removeCallbacksAndMessages(null)
        web?.let {
            (it.parent as? android.view.ViewGroup)?.removeView(it)
            it.stopLoading()
            it.clearHistory()
            it.clearCache(true)
            it.destroy()
        }
        web = null
        covers.clear()
        if (isolated) runCatching { WebStorage.getInstance().deleteAllData() }
        // Never clear the proxy while the process may still have pending requests.
        super.onDestroy()
    }
}
