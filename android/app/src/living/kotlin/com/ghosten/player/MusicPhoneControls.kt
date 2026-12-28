package com.ghosten.player

/** A navigation can discard an outstanding JS callback. Accept only the latest
 * generation. Rendering and cursor positioning are independent milestones. */
internal class PhoneFrame {
    private var generation = 0
    var pending = false
        private set
    var committed = false
        private set
    var replies = 0
        private set
    var since = 0L
        private set
    fun reset() {
        generation++
        pending = false
        committed = false
    }
    fun commit() {
        if (!committed) reset()
        committed = true
    }
    fun begin(ms: Long): Int? {
        if (pending) return null
        pending = true
        since = ms
        return ++generation
    }
    fun accept(ticket: Int): Boolean {
        if (ticket != generation || !pending) return false
        pending = false
        replies++
        return true
    }
    fun current(ticket: Int) = ticket == generation
    fun expired(ms: Long, advanced: Boolean) = ms >= if (committed || advanced) 90_000L else 25_000L
}

/** Remote cursor and pad focus only. No entered digits, phone or login state. */
internal class MusicPhoneControls {
    var x = 0.5f
        private set
    var y = 0.5f
        private set
    var pad = false
        private set
    var index = 4
        private set

    fun point(horizontal: Float, vertical: Float): Boolean {
        if (!(horizontal > 0 && horizontal < 1 && vertical > 0 && vertical < 1)) return false
        x = horizontal
        y = vertical
        return true
    }

    private var carryX = 0
    private var carryY = 0

    fun toggle() {
        carryX = 0
        carryY = 0
        pad = !pad
    }

    /** Relative movement in thousandths of the page, never field coordinates. */
    fun slide(dx: Int, dy: Int) {
        if (!pad) {
            x = (x + dx / 1000f).coerceIn(0.005f, 0.995f)
            y = (y + dy / 1000f).coerceIn(0.003f, 0.997f)
            return
        }
        carryX += dx
        carryY += dy
        val across = carryX / 160
        val down = carryY / 95
        carryX %= 160
        carryY %= 95
        val row = (index / 3 + down).coerceIn(0, 3)
        val column = (index % 3 + across).coerceIn(0, 2)
        if ((column == 0 && carryX < 0) || (column == 2 && carryX > 0)) carryX = 0
        if ((row == 0 && carryY < 0) || (row == 3 && carryY > 0)) carryY = 0
        index = row * 3 + column
    }

    fun move(dx: Int, dy: Int, repeat: Int) {
        if (pad) {
            index = ((index / 3 + dy + 4) % 4) * 3 + (index % 3 + dx + 3) % 3
        } else {
            val step = when {
                repeat < 3 -> 7f
                repeat < 10 -> 14f
                else -> 23f
            }
            x = (x + dx * step / WIDTH).coerceIn(0.005f, 0.995f)
            y = (y + dy * step / HEIGHT).coerceIn(0.003f, 0.997f)
        }
    }

    companion object {
        const val WIDTH = 420
        const val HEIGHT = 740
    }
}
