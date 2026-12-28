package com.ghosten.videoplayer

import android.app.ActivityManager
import android.content.Context
import android.os.SystemClock
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.LoadControl
import androidx.media3.exoplayer.upstream.DefaultAllocator

/** Per-decoder, memory-bounded readahead. No disk cache, URI or account data.
 * A larger target never becomes a startup requirement. Media3 still owns
 * allocation, first playback, seek recovery and byte-limit decisions. */
@UnstableApi
internal class LivingLoadControl(
    context: Context, private val analytics: LivingPlaybackAnalytics
) : DefaultLoadControl(
    // Keep Media3's concrete implementations of its Java default methods.
    // Kotlin "LoadControl by delegate" only forwarded the abstract allocator
    // here. The inherited fallback methods threw during ExoPlayer.build().
    DefaultAllocator(true, C.DEFAULT_BUFFER_SEGMENT_SIZE),
    120_000, 120_000, 1_500, 4_000,
    bufferBytes(context), false, 0, false
) {
    private var full = false
    private var lastStarvation = C.TIME_UNSET
    private var previousStarvation = C.TIME_UNSET

    override fun shouldContinueLoading(parameters: LoadControl.Parameters): Boolean {
        val allowed = super.shouldContinueLoading(parameters)
        if (parameters.targetLiveOffsetUs != C.TIME_UNSET) return allowed && parameters.bufferedDurationUs < 50_000_000L

        val observed = parameters.lastRebufferRealtimeMs
        if (observed > 0 && observed != lastStarvation) {
            previousStarvation = lastStarvation
            lastStarvation = observed
            full = false
        }
        val now = SystemClock.elapsedRealtime()
        // Short network hiccups expand prefetch for two minutes. Leave a
        // ten-second refill band to avoid repeatedly opening the same CDN.
        val seconds = when {
            !recent(now, lastStarvation) -> if (now < analytics.boostUntil) 90 else 50
            recent(now, previousStarvation) -> 120
            else -> 90
        }
        val ceiling = seconds * 1_000_000L
        if (parameters.bufferedDurationUs >= ceiling) full = true
        if (parameters.bufferedDurationUs < ceiling - 10_000_000L) full = false
        return allowed && !full
    }

    private fun recent(now: Long, time: Long) = time > 0 && now - time in 0L..120_000L

}

private fun bufferBytes(context: Context): Int {
    val memory = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
    val megabytes = (memory.memoryClass / 5).coerceIn(16, if (memory.isLowRamDevice) 32 else 96)
    return megabytes * 1024 * 1024
}
