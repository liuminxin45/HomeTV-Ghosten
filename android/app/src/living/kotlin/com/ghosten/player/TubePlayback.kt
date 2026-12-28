package com.ghosten.player

/** Pure end-of-item policy, shared by the embedded player and host JVM tests. */
internal object TubePlayback {
    enum class End { IGNORE, WAIT, NEXT, PAGE, DONE }

    fun end(state: Int, verified: Boolean, position: Int, duration: Int,
            index: Int, size: Int, cursor: Int, choosing: Boolean, controls: Boolean, more: Boolean): End {
        if (state != 0 || !verified || index !in 0 until size || duration <= 0 ||
            position < duration - 2 || position <= 0) return End.IGNORE
        if (choosing || controls || cursor != index) return End.WAIT
        if (index < size - 1) return End.NEXT
        return if (more) End.PAGE else End.DONE
    }

    fun skipRestricted(code: Int, automatic: Boolean, attempts: Int, index: Int, size: Int) =
        automatic && attempts in 0..2 && index in 0 until size - 1 && code in setOf(100, 101, 150)
}
