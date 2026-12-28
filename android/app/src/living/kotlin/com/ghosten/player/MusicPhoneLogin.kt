package com.ghosten.player

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Dialog
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.SystemClock
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import local.ghosten.trial.TrialLog
import org.json.JSONArray
import kotlin.math.roundToInt

/** Only the official page is an editor. The remote moves a local cursor or sends
 * individual keys directly to that WebView. No JS input, app-side text or submission. */
internal class MusicPhoneLogin(
    private val host: Activity, private val dialog: Dialog, private val web: WebView,
    private val frame: FrameLayout, private val after: (Long, () -> Unit) -> Unit,
    private val finish: (String) -> Unit
) {
    private val controls = MusicPhoneControls()
    private val density = host.resources.displayMetrics.density
    private fun px(n: Int) = (n * density).roundToInt()
    private val surface = Color.rgb(18, 19, 24)
    private val shade = Color.rgb(185, 189, 201)
    private val root = FrameLayout(host)
    private val help = LinearLayout(host)
    private val pad = LinearLayout(host)
    private val buttons = ArrayList<TextView>()
    private val pointer = View(host)
    private val invitation = ImageView(host)
    private val match = label("", 34)
    private var decision: ((Boolean) -> Unit)? = null
    private var confirmDown = false
    private var paired = false
    private var dragging = false
    private var lastMotion = 0L
    private val regular = listOf("1","2","3","4","5","6","7","8","9","删除","0","完成")
    private val mask = label("正在连接网易云音乐…", 16)
    private val instruction = label("方向键移动光标，确定点按", 16)
    private val action = label("菜单打开数字键盘，返回退出", 14, shade)
    private var stopped = false
    private var down = 0L
    private var start = 0L
    var visible = false
        private set
    var interacted = false
        private set

    private fun label(value: String, size: Int, color: Int = Color.WHITE) = TextView(host).apply {
        text = value
        textSize = size.toFloat()
        setTextColor(color)
        gravity = Gravity.CENTER
        isFocusable = false
    }

    private fun rounded(fill: Int, radius: Int) = GradientDrawable().apply {
        setColor(fill)
        cornerRadius = px(radius).toFloat()
    }

    @SuppressLint("ClickableViewAccessibility")
    fun show() {
        val width = px(MusicPhoneControls.WIDTH)
        val height = px(MusicPhoneControls.HEIGHT)
        root.setBackgroundColor(surface)
        frame.background = rounded(Color.WHITE, 22)
        frame.clipToOutline = true
        frame.pivotX = 0f
        frame.pivotY = 0f
        frame.addView(web, MATCH_PARENT, MATCH_PARENT)
        web.isFocusable = true
        web.isFocusableInTouchMode = true
        web.setOnTouchListener { _, event ->
            if (decision != null) return@setOnTouchListener true
            if (visible && event.actionMasked == MotionEvent.ACTION_DOWN) interacted = true
            !visible
        }
        pointer.background = rounded(0x681473ee, 15).apply { setStroke(px(3), Color.WHITE) }
        pointer.elevation = px(5).toFloat()
        pointer.visibility = View.INVISIBLE
        frame.addView(pointer, px(26), px(26))
        mask.setBackgroundColor(Color.argb(252, 18, 19, 24))
        frame.addView(mask, MATCH_PARENT, MATCH_PARENT)
        root.addView(frame, FrameLayout.LayoutParams(width, height))
        help.orientation = LinearLayout.VERTICAL
        help.gravity = Gravity.CENTER
        help.addView(label("网易云音乐", 15, shade))
        help.addView(label("手机号登录", 30).apply {
            typeface = Typeface.DEFAULT_BOLD
            setPadding(0, px(4), 0, px(22))
        })
        help.addView(instruction)
        help.addView(action.apply { setPadding(0, px(7), 0, px(14)) })
        pad.orientation = LinearLayout.VERTICAL
        invitation.visibility = View.GONE
        invitation.scaleType = ImageView.ScaleType.FIT_CENTER
        help.addView(invitation, px(186), px(186))
        match.visibility = View.GONE
        help.addView(match)
        regular.chunked(3).forEach { row ->
            val line = LinearLayout(host)
            row.forEach { text ->
                val b = label(text, if (text.length > 1) 14 else 19)
                buttons.add(b)
                line.addView(b, LinearLayout.LayoutParams(px(67), px(41)).apply {
                    setMargins(px(4), px(3), px(4), px(3))
                })
            }
            pad.addView(line)
        }
        pad.visibility = View.GONE
        help.addView(pad)
        root.addView(help, FrameLayout.LayoutParams(px(360), px(444)))
        root.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            val w = root.width.toFloat()
            val h = root.height.toFloat()
            val scale = minOf(w * 0.43f / width, h * 0.9f / height)
            frame.scaleX = scale
            frame.scaleY = scale
            frame.x = w * 0.30f - width * scale / 2
            frame.y = (h - height * scale) / 2
            help.pivotX = 0f
            help.pivotY = 0f
            val k = minOf(w * 0.46f / px(360), h * 0.94f / px(444))
            help.scaleX = k
            help.scaleY = k
            help.x = w * 0.73f - px(360) * k / 2
            help.y = (h - px(444) * k) / 2
        }
        dialog.setContentView(root)
        dialog.setOnCancelListener { finish("cancelled") }
        dialog.setOnKeyListener { _, _, e -> key(e) }
        dialog.window?.apply {
            addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
        dialog.show()
        dialog.window?.setLayout(MATCH_PARENT, MATCH_PARENT)
        web.requestFocus()
    }

    private val page = PhoneFrame()
    private val scripts = java.util.concurrent.atomic.AtomicInteger()
    private var failures = 0
    private var advanced = false
    private var ticket = 0
    private var matched = false
    private var moved = false
    private var measured = false
    private var visual = false
    private fun elapsed() = SystemClock.uptimeMillis() - start

    fun load() {
        start = SystemClock.uptimeMillis()
        web.settings.offscreenPreRaster = true
        web.loadUrl(ENTRY)
        after(3500, ::locate)
        after(7000) { if (!measured && !interacted) snapshot("ok") }
        after(25_000, ::watch)
    }

    fun progress(percent: Int) { if (percent >= 30) advanced = true }
    fun script() { scripts.incrementAndGet() }
    fun failure() { failures++ }

    fun navigation() {
        if (interacted || measured) return
        page.reset()
        matched = false
        visual = false
        ticket++
        after(1500, ::locate)
    }

    fun committed() {
        if (stopped || interacted || measured) return
        // Do not wait on evaluateJavascript or a second round-trip to the compositor
        // before handing the user the actual official page.
        page.commit()
        reveal()
        if (matched) confirmButton() else locate()
    }

    private fun reveal() {
        if (visible || stopped || !dialog.isShowing || !web.isShown || !web.hasWindowFocus()) return
        visible = true
        mask.visibility = View.GONE
        pointer.visibility = View.VISIBLE
        place()
        TrialLog.event("music", "auth", "ok", elapsed(), mapOf("scene" to 25))
    }

    private fun confirmButton() {
        if (stopped || measured || interacted || !matched) return
        if (!page.committed && !visual) return
        reveal()
        if (!visible) return after(350, ::confirmButton)
        measured = true
        place()
        TrialLog.event("music", "auth", "ok", elapsed(), mapOf("scene" to 21))
    }

    private fun watch() {
        if (measured || interacted) return
        val ms = elapsed()
        val expired = page.expired(ms, advanced || scripts.get() > 0 || matched)
        snapshot(if (expired) "timeout" else "warn")
        if (expired) return finish(if (advanced || page.committed) "page_timeout" else "connect_timeout")
        after(90_000L - ms, ::watch)
    }

    // Only fixed numeric phases of the untouched first screen. No URL or text.
    private fun snapshot(status: String) {
        val ms = elapsed()
        TrialLog.event("music", "auth", status, ms, mapOf(
            "scene" to 24, "attempts" to scripts.get().coerceAtMost(100), "count" to page.replies,
            "partial" to if (page.pending) 1 else 0, "probe_ms" to if (page.pending) ms - page.since else 0L,
            "rendered" to if (page.committed) 1 else 0, "ready" to if (matched) 1 else 0,
            "frames" to if (visual) 1 else 0, "failures" to failures,
            "resumed" to if (web.hasWindowFocus()) 1 else 0))
    }

    private fun locate() {
        if (stopped || measured || interacted || matched || page.pending) return
        if (!web.hasWindowFocus() || web.width <= 0 || web.height <= 0) return after(400, ::locate)
        if (page.committed) reveal()
        val id = page.begin(elapsed()) ?: return
        web.evaluateJavascript(BUTTON) { result ->
            if (stopped || interacted || !page.accept(id)) return@evaluateJavascript
            val found = runCatching {
                val pos = JSONArray(result)
                val point = if (moved) MusicPhoneControls() else controls
                pos.length() == 2 && point.point(pos.getDouble(0).toFloat(), pos.getDouble(1).toFloat())
            }.getOrDefault(false)
            if (!found) return@evaluateJavascript after(600, ::locate)
            matched = true
            if (page.committed) return@evaluateJavascript confirmButton()
            val nav = ticket
            web.postVisualStateCallback(id.toLong(), object : WebView.VisualStateCallback() {
                override fun onComplete(requestId: Long) {
                    if (stopped || interacted || ticket != nav || !page.current(id)) return
                    visual = true
                    confirmButton()
                }
            })
        }
    }

    fun offer(side: Int, bits: ByteArray): Boolean {
        if (stopped || paired || decision != null || controls.pad || !dialog.isShowing ||
            side !in 21..73 || bits.size != side * side) return false
        val span = side + 8
        val scale = (px(186) / span).coerceAtLeast(1)
        val width = span * scale
        val pixels = IntArray(width * width) { Color.WHITE }
        for (y in 0 until side) for (x in 0 until side) {
            if (bits[y * side + x].toInt() == 1) {
                for (line in 0 until scale) {
                    val from = ((y + 4) * scale + line) * width + (x + 4) * scale
                    pixels.fill(Color.BLACK, from, from + scale)
                }
            }
        }
        val bitmap = Bitmap.createBitmap(pixels, width, width, Bitmap.Config.ARGB_8888)
        invitation.setImageBitmap(bitmap)
        invitation.scaleType = ImageView.ScaleType.CENTER
        invitation.setBackgroundColor(Color.WHITE)
        invitation.visibility = View.VISIBLE
        instruction.text = "手机相机扫码，连接触控板"
        action.text = "仅限可信家庭网络，配对后用遥控器确认"
        return true
    }

    private fun clearQr() {
        invitation.visibility = View.GONE
        invitation.setImageDrawable(null)
    }

    fun ask(code: Int, answer: (Boolean) -> Unit): Boolean {
        if (stopped || !web.hasWindowFocus() || controls.pad || down != 0L || code !in 1000..9999 ||
            decision != null || paired || invitation.visibility != View.VISIBLE) return false
        clearQr()
        decision = answer
        confirmDown = false
        match.text = code.toString().toCharArray().joinToString("  ")
        match.visibility = View.VISIBLE
        instruction.text = "核对手机上的触控配对码"
        action.text = "一致请按遥控器确定，返回拒绝"
        return true
    }

    private fun decide(ok: Boolean) {
        val answer = decision ?: return
        decision = null
        match.visibility = View.GONE
        match.text = ""
        paired = ok && !stopped && web.hasWindowFocus()
        if (paired) {
            instruction.text = "已连接手机触控板"
            action.text = "轻点选择，按住拖动，返回退出"
            // Only the TV has the layout for digits. The phone sends relative
            // cursor motion, never phone numbers, codes or selected keys.
            val digits = (0..9).toList().shuffled(java.security.SecureRandom()).iterator()
            for (i in regular.indices) if (regular[i].length == 1) buttons[i].text = digits.next().toString()
        }
        answer(paired)
    }

    private fun cancelDrag() {
        if (!dragging) return
        dragging = false
        if (down != 0L && !stopped) touch(MotionEvent.ACTION_CANCEL)
        down = 0L
    }

    private fun guardDrag() {
        if (!dragging || stopped) return
        val left = 1800L - (SystemClock.uptimeMillis() - lastMotion)
        if (left > 0) after(left, ::guardDrag) else cancelDrag()
    }

    fun disconnected() {
        if (stopped) return
        clearQr()
        val wasPaired = paired
        decide(false)
        cancelDrag()
        paired = false
        if (controls.pad) togglePad()
        regular.forEachIndexed { i, s -> buttons[i].text = s }
        instruction.text = if (wasPaired) "手机已断开，可继续用遥控器" else "未连接手机，可使用遥控器"
        action.text = "方向键移动，确定点按，菜单打开数字键盘"
    }

    /** Routed exclusively to this dialog's own WebView and local keypad. */
    fun gesture(op: String, dx: Int, dy: Int): Boolean {
        if (stopped || !paired || !dialog.isShowing || !web.hasWindowFocus() ||
            dx !in -250..250 || dy !in -250..250) return false
        if (!visible || down != 0L && !dragging) return true
        when (op) {
            "move" -> {
                moved = true
                controls.slide(dx, dy)
                if (controls.pad) highlight() else {
                    place()
                    if (dragging) {
                        lastMotion = SystemClock.uptimeMillis()
                        touch(MotionEvent.ACTION_MOVE)
                    }
                }
            }
            "keys" -> if (!dragging) togglePad()
            "tap" -> if (!dragging) {
                if (controls.pad) typeDigit() else {
                    web.requestFocus()
                    down = SystemClock.uptimeMillis()
                    touch(MotionEvent.ACTION_DOWN)
                    touch(MotionEvent.ACTION_UP)
                    down = 0L
                    // Keep the TV pad reachable even if the platform IME opens.
                    after(250) { if (paired) hideIme() }
                }
            }
            "drag" -> if (!controls.pad && !dragging) {
                web.requestFocus()
                dragging = true
                down = SystemClock.uptimeMillis()
                lastMotion = down
                touch(MotionEvent.ACTION_DOWN)
                guardDrag()
            }
            "release" -> if (dragging) {
                touch(MotionEvent.ACTION_UP)
                dragging = false
                down = 0L
            }
            "cancel" -> cancelDrag()
            else -> return false
        }
        return true
    }

    private fun place() {
        pointer.x = controls.x * web.width - px(13)
        pointer.y = controls.y * web.height - px(13)
    }

    private fun togglePad() {
        controls.toggle()
        clearQr()
        hideIme()
        pad.visibility = if (controls.pad) View.VISIBLE else View.GONE
        pointer.visibility = if (controls.pad) View.INVISIBLE else View.VISIBLE
        instruction.text = when {
            controls.pad && paired -> "滑动选数字，轻点输入"
            controls.pad -> "选择数字，确定输入"
            paired -> "已连接手机触控板"
            else -> "方向键移动光标，确定点按"
        }
        action.text = when {
            controls.pad -> "完成或返回可继续移动光标"
            paired -> "轻点选择，按住拖动，返回退出"
            else -> "菜单打开数字键盘，返回退出"
        }
        if (controls.pad) highlight()
    }

    private fun highlight() {
        buttons.forEachIndexed { i, b ->
            val selected = i == controls.index
            b.background = rounded(if (selected) Color.WHITE else Color.rgb(47, 49, 60), 14)
            b.setTextColor(if (selected) Color.BLACK else Color.WHITE)
        }
    }

    private fun touch(action: Int) {
        val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action,
            web.width * controls.x, web.height * controls.y, 0)
        event.source = android.view.InputDevice.SOURCE_TOUCHSCREEN
        try { web.dispatchTouchEvent(event) } finally { event.recycle() }
    }

    private fun typeDigit() {
        val code = when (controls.index) {
            9 -> KeyEvent.KEYCODE_DEL
            11 -> return togglePad()
            else -> KeyEvent.KEYCODE_0 + (buttons[controls.index].text.toString().toIntOrNull() ?: return)
        }
        web.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
        web.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code))
    }

    private fun key(e: KeyEvent): Boolean {
        val code = e.keyCode
        val press = e.action == KeyEvent.ACTION_DOWN
        val first = press && e.repeatCount == 0
        if (decision != null) {
            when (code) {
                KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> {
                    if (first) confirmDown = true
                    if (e.action == KeyEvent.ACTION_UP && confirmDown) decide(!e.isCanceled)
                }
                KeyEvent.KEYCODE_BACK, KeyEvent.KEYCODE_ESCAPE -> if (e.action == KeyEvent.ACTION_UP) decide(false)
                KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent.KEYCODE_VOLUME_MUTE -> return false
            }
            return true
        }
        if (first && dragging) cancelDrag()
        if (code == KeyEvent.KEYCODE_BACK || code == KeyEvent.KEYCODE_ESCAPE) {
            if (e.action == KeyEvent.ACTION_UP && !e.isCanceled) {
                if (controls.pad) togglePad() else finish("cancelled")
            }
            return true
        }
        if (!visible || stopped) return code !in listOf(KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_VOLUME_DOWN,
            KeyEvent.KEYCODE_VOLUME_MUTE)
        when (code) {
            KeyEvent.KEYCODE_MENU -> if (first && down == 0L) togglePad()
            KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_DPAD_DOWN,
            KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT -> if (press) {
                val dx = when (code) { KeyEvent.KEYCODE_DPAD_LEFT -> -1; KeyEvent.KEYCODE_DPAD_RIGHT -> 1; else -> 0 }
                val dy = when (code) { KeyEvent.KEYCODE_DPAD_UP -> -1; KeyEvent.KEYCODE_DPAD_DOWN -> 1; else -> 0 }
                moved = true
                controls.move(dx, dy, e.repeatCount)
                if (controls.pad) highlight() else {
                    place()
                    if (down != 0L) touch(MotionEvent.ACTION_MOVE)
                }
            }
            KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> {
                if (first && down == 0L) {
                    if (controls.pad) typeDigit() else {
                        down = SystemClock.uptimeMillis()
                        web.requestFocus()
                        touch(MotionEvent.ACTION_DOWN)
                    }
                } else if (e.action == KeyEvent.ACTION_UP && down != 0L) {
                    touch(if (e.isCanceled) MotionEvent.ACTION_CANCEL else MotionEvent.ACTION_UP)
                    down = 0L
                }
            }
            else -> return false
        }
        return true
    }

    private fun hideIme() {
        val ime = host.getSystemService(Activity.INPUT_METHOD_SERVICE) as? InputMethodManager
        ime?.hideSoftInputFromWindow(web.windowToken, 0)
    }

    fun close() {
        decide(false)
        clearQr()
        cancelDrag()
        stopped = true
        dialog.setOnKeyListener(null)
        hideIme()
    }

    companion object {
        const val ENTRY = "https://music.163.com/m/login"
        const val BUTTON = """
(function(){
  if (location.origin !== 'https://music.163.com' || location.pathname !== '/m/login') return null;
  const candidates = Array.from(document.querySelectorAll('button')).filter(function(b){
    if (b.disabled || b.textContent.trim() !== '手机号登录') return false;
    const r=b.getBoundingClientRect(), s=getComputedStyle(b);
    const hit=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2);
    return r.width >= 64 && r.height >= 20 && s.visibility === 'visible' && Number(s.opacity)>0 &&
      !!hit && b.contains(hit);
  });
  if (candidates.length !== 1) return null;
  const r=candidates[0].getBoundingClientRect();
  return [(r.left+r.width/2)/innerWidth,(r.top+r.height/2)/innerHeight];
})()
        """
    }
}
