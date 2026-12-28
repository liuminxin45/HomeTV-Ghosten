package com.ghosten.player

import kotlin.math.roundToInt

/** The official desktop page lays out in CSS pixels. Android views use physical pixels. */
internal class MusicLoginLayout(density: Float) {
    private val scale = density.takeIf { it.isFinite() && it in 0.5f..5f } ?: 1f
    val width = (CSS_WIDTH * scale).roundToInt()
    val height = (CSS_HEIGHT * scale).roundToInt()

    fun toPixels(rect: IntArray): IntArray? {
        if (rect.size != 4) return null
        val (x, y, w, h) = rect
        if (w !in 360..CSS_WIDTH || h !in 240..CSS_HEIGHT ||
            x !in 0..(CSS_WIDTH - w) || y !in 0..(CSS_HEIGHT - h)) return null
        // Round edges rather than dimensions so the right and bottom stay in bounds.
        fun dx(value: Int) = (value * width.toFloat() / CSS_WIDTH).roundToInt()
        fun dy(value: Int) = (value * height.toFloat() / CSS_HEIGHT).roundToInt()
        return intArrayOf(dx(x), dy(y), dx(x + w) - dx(x), dy(y + h) - dy(y))
    }

    companion object {
        const val CSS_WIDTH = 1180
        const val CSS_HEIGHT = 760
    }
}

/** Ephemeral visual milestones. Only the WebView on the UI thread updates these.
 * They cannot approve a login. They contain no URL, challenge or account data. */
internal class MusicFormProgress {
    private var visible = false
    private var requested = false
    private var checks = 0
    var measured = false
        private set
    val original get() = !measured && visible && requested && checks >= 2
    val shown get() = measured || original
    val state get() = when {
        measured -> "ready"
        original -> "original"
        requested -> "preparing"
        visible -> "rendering"
        else -> "connecting"
    }


    fun committed() { visible = true }
    fun formRequested() { requested = true }
    fun checked() { if (requested && checks < 2) checks++ }
    fun located() { measured = true }
}

/** Time is monotonic and relative to this visit. Only fresh, bounded milestones
 * can extend a load. Repeated requests or a hung renderer cannot keep it alive. */
internal class MusicPageLoad {
    private var document = false
    private var assets = false
    private var frame = false
    private var committed = false
    private var key = false
    private var scanEnd: Long? = null

    // The page may spend a long time bootstrapping before it can ask for an
    // authorization. Only the first request or actually observed form starts
    // this deadline. Repaints, subsequent requests and polls cannot renew it.
    fun startScan(ms: Long): Boolean {
        if (scanEnd != null) return false
        scanEnd = ms + SCAN_MS
        return true
    }

    fun scanLeft(ms: Long): Long? = scanEnd?.let { (it - ms).coerceAtLeast(0L) }

    private val ceiling: Long get() = when {
        scanEnd != null -> maxOf(until, checkNotNull(scanEnd) - SCAN_MS + 30_000L)
        // Do not require a visible frame here: a slow script can block
        // frame creation. A completed probe in this visit, an approved
        // request, and a second blocked probe are independent evidence.
        responses > 0 && (frame || document || committed) && fault == 0 -> MAX_WAIT_MS
        else -> SHELL_LIMIT_MS
    }
    private var checks = 0
    private var scriptCount = 0
    private var browserStep = 0
    private var until = 18_000L
    private var advancedAt = 0L

    private fun advance(ms: Long, allowance: Long) {
        val next = (ms + allowance).coerceAtMost(ceiling)
        if (next > until) {
            advancedAt = ms
            until = next
        }
    }

    fun request() { document = true }

    fun asset(ms: Long, script: Boolean) {
        if (!assets) {
            assets = true
            advance(ms, 26_000L)
        }
        if (script && scriptCount < 40) {
            scriptCount++
            if (scriptCount == 1 || scriptCount % 8 == 0) advance(ms, 36_000L)
        }
    }

    fun loginFrame(ms: Long) {
        if (frame) return
        frame = true
        advance(ms, 36_000L)
    }

    fun commit(ms: Long) {
        if (committed) return
        committed = true
        advance(ms, 26_000L)
    }

    fun browser(ms: Long, percent: Int) {
        // The initial 10% is emitted even when the first connection never succeeds.
        val step = percent.coerceIn(0, 100) / 10
        if (step <= 1 || step <= browserStep) return
        browserStep = step
        advance(ms, 26_000L)
    }

    fun challenge(ms: Long) {
        if (key) return
        key = true
        advance(ms, 30_000L)
    }

    fun poll(ms: Long) {
        if (!key || checks >= 2) return
        checks++
        advance(ms, 22_000L)
    }

    // The desktop shell itself runs scripts before it creates /login. A busy
    // shell can block both that request and the next geometry callback. Tie
    // the extra budget to the *same outstanding renderer call* in either
    // document. Static HTML, styles, an idle page or a failed frame get none.
    private var probeAt: Long? = null
    private var credited = 0L
    private var longest = 0L
    private var responses = 0
    private var childReady = 0
    private var failures = 0
    private var fault = 0
    private var http = 0

    fun beginProbe(ms: Long) {
        if (probeAt == null) probeAt = ms
    }

    fun cancelProbe() { probeAt = null }

    private fun inFlight(ms: Long) = probeAt?.let { (ms - it).coerceAtLeast(0L) } ?: 0L

    private fun credit(ms: Long): Long {
        if (scriptCount == 0 || !(document || committed || frame) || fault in 1..3) return 0L
        if (!frame && fault != 0) return 0L
        val start = probeAt ?: return 0L
        // Never revive a visit already expired before this call, or count
        // work that ran before a later resource advanced the deadline.
        if (start >= until) return 0L
        return (ms - maxOf(start + 2_000L, advancedAt)).coerceIn(0L, (ceiling - until).coerceAtLeast(0L))
    }

    fun endProbe(ms: Long, ready: Int) {
        if (probeAt == null) return
        val work = credit(ms)
        until += work
        credited += work
        longest = maxOf(longest, inFlight(ms))
        responses = (responses + 1).coerceAtMost(999)
        childReady = maxOf(childReady, ready.coerceIn(0, 3))
        probeAt = null
    }

    fun resourceFailure(reason: Int, status: Int = 0) {
        if (reason !in 1..6) return
        failures = (failures + 1).coerceAtMost(99)
        // A failed login document takes precedence over auxiliary resources.
        if (fault == 0 || reason <= 3 && fault > 3) {
            fault = reason
            http = status.takeIf { it in 400..599 } ?: 0
        }
    }

    fun snapshot(ms: Long): Map<String, Number> = mapOf(
        "scene" to 18, "attempts" to scriptCount, "count" to responses,
        "partial" to if (probeAt == null) 0 else 1,
        "ready" to childReady, "rendered" to if (committed) 1 else 0,
        "stall_ms" to credited + credit(ms), "probe_ms" to maxOf(longest, inFlight(ms)),
        "failures" to failures, "reason" to fault, "http" to http
    )

    fun remaining(ms: Long) = (until + credit(ms) - ms).coerceAtLeast(0L)

    fun stage(form: MusicFormProgress): String = when {
        form.shown || key -> form.state
        frame -> "login_frame"
        scriptCount > 0 -> "scripts"
        assets -> "assets"
        committed -> "rendering"
        document -> "document"
        else -> "connecting"
    }

    val failure get() = when {
        key -> "form_timeout"
        frame || scriptCount > 0 -> "script_timeout"
        assets || committed || browserStep > 0 -> "page_timeout"
        else -> "connect_timeout"
    }

    companion object {
        const val SHELL_LIMIT_MS = 120_000L
        const val MAX_WAIT_MS = 300_000L
        const val SCAN_MS = 150_000L
        const val VISIT_LIMIT_MS = 10_000L + MAX_WAIT_MS + SCAN_MS
    }
}
