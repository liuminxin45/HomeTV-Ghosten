package com.ghosten.player

import android.app.Activity
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Empty evidence is preferable to attributing a late frame to the wrong episode.
 * Only a local nonce, elapsed frame time and a Boolean cross the channel. */
internal class FollowProof(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "living/follow-proof")
    private var current: Witness? = null

    private fun find(view: View): PlayerView? {
        if (view is PlayerView) return view
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) find(view.getChildAt(i))?.let { return it }
        }
        return null
    }

    private inner class Witness(val token: Long, val view: PlayerView, val player: Player) : Player.Listener {
        private var frameAt: Long? = null
        private val armedAt = SystemClock.elapsedRealtime()
        private var reported = false
        override fun onRenderedFirstFrame() {
            if (current !== this || view.player !== player) return
            frameAt = player.currentPosition
            if (!reported) {
                reported = true
                channel.invokeMethod("rendered", listOf(token, SystemClock.elapsedRealtime() - armedAt))
            }
        }
        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) { frameAt = null }
        override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int) {
            if (frameAt != null) frameAt = newPosition.positionMs
        }
        fun advanced(): Boolean {
            val start = frameAt ?: return false
            return view.isShown && view.player === player && player.isPlaying && player.currentPosition - start >= 500
        }
    }

    private fun reset() {
        val last = current
        current = null
        if (last != null) runCatching { last.player.removeListener(last) }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            val token = (call.arguments as? Number)?.toLong()
            val ok = runCatching {
                if (token == null) return@runCatching false
                if (call.method == "arm") {
                    reset()
                    val view = find(activity.window.decorView) ?: return@runCatching false
                    val player = view.player ?: return@runCatching false
                    current = Witness(token, view, player).also { player.addListener(it) }
                    return@runCatching true
                }
                val witness = current ?: return@runCatching false
                if (token != witness.token) return@runCatching false
                val played = call.method == "check" && witness.advanced()
                if (played || call.method == "stop") reset()
                played
            }.getOrDefault(false)
            result.success(ok)
        }
    }

    fun close() {
        reset()
        channel.setMethodCallHandler(null)
    }
}
