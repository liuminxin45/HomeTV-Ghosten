package com.ghosten.videoplayer

import android.os.SystemClock
import local.ghosten.trial.TrialLog
import androidx.media3.common.PlaybackException
import androidx.media3.datasource.HttpDataSource
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import java.util.concurrent.atomic.AtomicLong

/** Owned by one ExoPlayer. Only the byte counter crosses from load workers.
 * Use actual transfers even for one long progressive request, where the
 * bandwidth estimator may not post any samples until the request ends. */
@UnstableApi
internal class LivingPlaybackAnalytics : AnalyticsListener, TransferListener {
    private val transferred = AtomicLong()
    private var lastSample = SystemClock.elapsedRealtime()
    private var lastLog = lastSample
    private var lowSamples = 0
    private var rateKbps = 0L
    private var transferKbps = 0L
    private var videoKbps = 0
    private var audioKbps = 0
    private var reportedDrops = 0L
    private var dropped = 0L
    private var rendered = 0
    private var aheadMs = 0L

    @Volatile var boostUntil = 0L
        private set

    override fun onMediaItemTransition(eventTime: AnalyticsListener.EventTime, mediaItem: MediaItem?, reason: Int) {
        transferred.set(0)
        lastSample = SystemClock.elapsedRealtime()
        lastLog = lastSample
        lowSamples = 0
        boostUntil = 0
        transferKbps = 0
        rateKbps = 0
        reportedDrops = 0
        dropped = 0
        rendered = 0
        videoKbps = 0
        audioKbps = 0
        aheadMs = 0
    }

    override fun onTransferInitializing(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) = Unit
    override fun onTransferStart(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) = Unit
    override fun onTransferEnd(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) = Unit
    override fun onBytesTransferred(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean, bytesTransferred: Int) {
        if (isNetwork && bytesTransferred > 0) transferred.addAndGet(bytesTransferred.toLong())
    }

    override fun onBandwidthEstimate(
        eventTime: AnalyticsListener.EventTime, totalLoadTimeMs: Int, totalBytesLoaded: Long, bitrateEstimate: Long
    ) {
        if (totalLoadTimeMs >= 100 && totalBytesLoaded >= 65536) {
            transferKbps = totalBytesLoaded * 8 / totalLoadTimeMs
        }
    }

    override fun onPlayerError(eventTime: AnalyticsListener.EventTime, error: PlaybackException) {
        // Keep only typed codes. Media3 messages may include headers, URLs or response bodies.
        val metrics = mutableMapOf<String, Number>("code" to error.errorCode.coerceAtLeast(0))
        val response = generateSequence<Throwable>(error) { it.cause }.take(6)
            .filterIsInstance<HttpDataSource.InvalidResponseCodeException>().firstOrNull()
        if (response != null && response.responseCode in 100..599) metrics["http"] = response.responseCode
        TrialLog.event("player", "media_error", "error", metrics = metrics)
    }

    override fun onDroppedVideoFrames(eventTime: AnalyticsListener.EventTime, droppedFrames: Int, elapsedMs: Long) {
        reportedDrops += droppedFrames
        dropped = maxOf(dropped, reportedDrops)
    }

    private fun kbps(format: Format?): Int {
        if (format == null) return 0
        val bits = if (format.averageBitrate > 0) format.averageBitrate else format.peakBitrate
        return bits.coerceAtLeast(0) / 1000
    }

    // Reuse the existing player application-looper heartbeat. No new timer,
    // platform channel or UI rebuild. Ignore an intentionally full buffer.
    fun tick(player: ExoPlayer) {
        val now = SystemClock.elapsedRealtime()
        val elapsed = now - lastSample
        if (elapsed < 3000) return
        val bytes = transferred.getAndSet(0)
        lastSample = now
        if (!player.playWhenReady || elapsed > 8000) {
            lowSamples = 0
            return
        }
        rateKbps = bytes * 8 / elapsed
        videoKbps = kbps(player.videoFormat)
        audioKbps = kbps(player.audioFormat)
        aheadMs = player.totalBufferedDuration
        player.videoDecoderCounters?.let {
            it.ensureUpdated()
            rendered = it.renderedOutputBufferCount
            dropped = maxOf(reportedDrops, it.droppedBufferCount.toLong())
        }
        val demand = (videoKbps + audioKbps) * player.playbackParameters.speed
        val low = videoKbps > 0 && aheadMs < 20000 && player.isLoading && rateKbps < demand * 1.2f
        lowSamples = if (low) lowSamples + 1 else 0
        if (lowSamples >= 2) boostUntil = now + 60000
        if (now - lastLog >= 30000) {
            report()
            lastLog = now
        }
    }

    override fun onPlayerReleased(eventTime: AnalyticsListener.EventTime) {
        if (rendered > 0 || dropped > 0 || rateKbps > 0) report()
    }

    private fun report() {
        TrialLog.event("player", "media", metrics = mapOf(
            "delivery_kbps" to rateKbps, "transfer_kbps" to transferKbps, "video_kbps" to videoKbps,
            "audio_kbps" to audioKbps, "ahead_ms" to aheadMs.coerceAtLeast(0),
            "rendered" to rendered, "dropped" to dropped
        ))
    }
}
