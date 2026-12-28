package com.ghosten.player

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Decode a single keyframe without touching the main player. Never pass a
 * signed URL to a retriever or persist it in the upstream thumbnail cache.
 * Protected playback uses exactly the existing local, expiring stream lease.
 */
internal class LivingPreview(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "living/preview")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val busy = AtomicBoolean()
    private var closed = false
    @Volatile private var token: Long? = null

    init {
        channel.setMethodCallHandler { call, result ->
            val id = call.argument<Number>("token")?.toLong()
            if (call.method == "cancel") {
                if (token == id) token = null
                return@setMethodCallHandler result.success(null)
            }
            val source = call.argument<String>("source")
            val at = call.argument<Number>("ms")?.toLong()
            if (call.method != "frame" || id == null || source == null || at == null ||
                at !in 0L..604800000L || Build.VERSION.SDK_INT < 27 || closed ||
                !busy.compareAndSet(false, true)
            ) {
                result.success(null)
            } else {
                token = id
                worker.execute {
                    val data = runCatching { decode(source, at, id) }.getOrNull()
                    busy.set(false)
                    main.post { if (!closed) result.success(if (token == id) data else null) }
                }
            }
        }
    }

    @android.annotation.TargetApi(27)
    private fun decode(source: String, ms: Long, id: Long): ByteArray? {
        val uri = Uri.parse(source)
        val retriever = MediaMetadataRetriever()
        var range: PreviewRanges? = null
        try {
            if (uri.scheme == "asset") {
                val name = uri.path?.removePrefix("/") ?: return null
                if (!name.startsWith("flutter_assets/assets/living/") || name.contains("..")) return null
                context.assets.openFd(name).use {
                    retriever.setDataSource(it.fileDescriptor, it.startOffset, it.length)
                }
            } else {
                if (uri.scheme !in listOf("https", "http") || uri.userInfo != null || uri.host.isNullOrEmpty()) return null
                if (uri.host == "127.0.0.1" && !Regex("/[a-f0-9]{48}\\.[a-zA-Z0-9]{1,4}").matches(uri.path.orEmpty())) return null
                if (uri.lastPathSegment?.substringAfterLast('.')?.lowercase() in listOf("m3u8", "mpd", "ts")) return null
                val access = PreviewRanges(URL(source)) { token != id }
                range = access
                retriever.setDataSource(access)
            }
            val bitmap = retriever.getScaledFrameAtTime(
                ms * 1000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 320, 180
            ) ?: return null
            return try {
                val bytes = ByteArrayOutputStream()
                if (bitmap.compress(Bitmap.CompressFormat.JPEG, 80, bytes)) bytes.toByteArray() else null
            } finally {
                bitmap.recycle()
            }
        } finally {
            range?.close()
            retriever.release()
        }
    }

    fun close() {
        closed = true
        channel.setMethodCallHandler(null)
        token = null
        worker.shutdownNow()
    }
}

/** Random access with at most eight 256 KiB windows. No redirect,
 * persistent cache or full downloads for servers without Range support. */
private class PreviewRanges(private val url: URL, private val cancelled: () -> Boolean) : MediaDataSource() {
    private val until = SystemClock.elapsedRealtime() + 2200
    private var requests = 0
    private var total = -1L
    private var start = -1L
    private val window = ByteArray(256 * 1024)
    private var valid = 0
    @Volatile private var closed = false

    private fun fill(offset: Long): Boolean {
        if (closed || cancelled() || ++requests > 8 || SystemClock.elapsedRealtime() >= until) return false
        val connection = url.openConnection() as HttpURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 850
            connection.readTimeout = 850
            connection.useCaches = false
            connection.setRequestProperty("Cookie", "")
            connection.setRequestProperty("Accept-Encoding", "identity")
            connection.setRequestProperty("Range", "bytes=$offset-${offset + window.size - 1}")
            if (connection.responseCode != 206) return false
            val range = Regex("""bytes (\d+)-(\d+)/(\d+)""").matchEntire(
                connection.getHeaderField("Content-Range") ?: return false
            ) ?: return false
            val (first, last, length) = range.destructured
            val count = last.toLong() - offset + 1
            if (first.toLong() != offset || count !in 1L..window.size.toLong() ||
                length.toLong() <= last.toLong() || (total >= 0 && length.toLong() != total)
            ) return false
            total = length.toLong()
            valid = 0
            start = offset
            connection.inputStream.use { stream ->
                while (valid < count && !closed && !cancelled() && SystemClock.elapsedRealtime() < until) {
                    val read = stream.read(window, valid, count.toInt() - valid)
                    if (read <= 0) break
                    valid += read
                }
            }
            return valid > 0
        } catch (_: Exception) {
            return false
        } finally {
            connection.disconnect()
        }
    }

    @Synchronized override fun getSize(): Long {
        if (total < 0) fill(0)
        return total
    }

    @Synchronized override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (closed || cancelled() || position < 0 || (total >= 0 && position >= total)) return -1
        if (size == 0) return 0
        if ((position < start || position >= start + valid) && !fill(position)) return -1
        val index = (position - start).toInt()
        val n = minOf(size, valid - index)
        window.copyInto(buffer, offset, index, index + n)
        return n
    }

    override fun close() {
        closed = true
    }
}
