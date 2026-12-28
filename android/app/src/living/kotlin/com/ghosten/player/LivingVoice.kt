package com.ghosten.player

import android.Manifest.permission.RECORD_AUDIO
import android.app.Activity
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import java.util.ArrayDeque

/** One foreground owner. The channel and permission state live on the main
 * thread. The audio thread owns all access to the Android audio objects. */
internal class LivingVoice(private val activity: Activity, messenger: BinaryMessenger) {
    companion object { const val REQUEST = 713 }

    private val channel = MethodChannel(messenger, "living/voice")
    private val main = Handler(Looper.getMainLooper())
    private val lazyThread = lazy {
        HandlerThread("LivingVoice", Process.THREAD_PRIORITY_AUDIO).apply { start() }
    }
    private val audio by lazy { Handler(lazyThread.value.looper) }
    private var resumed = false
    private var requesting = false
    private var startResult: Result? = null
    private var id = 0
    private var session: AudioSession? = null

    init {
        channel.setMethodCallHandler { call, reply ->
            val token = call.argument<Int>("id")
            val current = session
            when {
                call.method == "start" && token != null -> start(token, reply)
                token != id -> reply.success(null)
                call.method == "stop" -> stop(reply)
                current == null -> reply.success(null)
                call.method == "play" -> {
                    val pcm = call.argument<ByteArray>("pcm")
                    if (pcm == null || pcm.size % 2 != 0 || pcm.size > 480_000) {
                        reply.error("invalid", null, null)
                    } else audio.post { current.play(pcm, reply) }
                }
                call.method == "drain" -> audio.post { current.drain(reply) }
                call.method == "interrupt" -> audio.post { current.interrupt(reply) }
                else -> reply.notImplemented()
            }
        }
    }

    private fun start(token: Int, reply: Result) {
        if (startResult != null || session != null || requesting) return reply.error("busy", null, null)
        if (!resumed || activity.isFinishing) return reply.error("canceled", null, null)
        id = token
        startResult = reply
        if (activity.checkSelfPermission(RECORD_AUDIO) == PERMISSION_GRANTED) {
            open()
        } else {
            requesting = true
            try {
                activity.requestPermissions(arrayOf(RECORD_AUDIO), REQUEST)
            } catch (_: Exception) {
                permissionResult(intArrayOf())
            }
        }
    }

    fun permissionResult(grants: IntArray) {
        if (!requesting) return
        requesting = false
        if (grants.firstOrNull() == PERMISSION_GRANTED) open() else stop(reason = "permission")
    }

    private fun open() {
        if (!resumed || requesting || startResult == null || session != null) return
        val token = id
        val live = AudioSession(audio) { source, event, data ->
            main.post {
                if (session !== source) return@post
                when (event) {
                    "ready" -> {
                        startResult?.success(data)
                        startResult = null
                    }
                    "error" -> stop(reason = data as String)
                    "frame" -> channel.invokeMethod("frame", listOf(token, data), source.ack)
                }
            }
        }
        session = live
        audio.post { live.open() }
    }

    fun resume() {
        resumed = true
        open()
    }

    fun pause() {
        resumed = false
        // The system permission sheet also pauses the activity. No capture
        // can start until permissionResult and resume have both run.
        if (session != null) stop()
    }

    fun stop(reply: Result? = null, reason: String = "canceled") {
        val live = session
        val pending = startResult
        session = null
        startResult = null
        pending?.error(reason, null, null)
        if (live != null) {
            live.cancelled = true
            audio.post {
                live.release()
                reply?.success(null)
            }
            if (pending == null && reply == null) channel.invokeMethod("error", listOf(id, reason))
        } else reply?.success(null)
        id = 0
    }

    fun close() {
        stop()
        channel.setMethodCallHandler(null)
        if (lazyThread.isInitialized()) lazyThread.value.quitSafely()
    }
}

/** One audio worker uses non-blocking reads and writes so that a barge-in
 * never waits behind a queued sentence. PCM stays in this session's memory. */
private class AudioSession(
    private val worker: Handler,
    private val emit: (AudioSession, String, Any) -> Unit
) : Runnable {
    @Volatile var cancelled = false
    private var recorder: AudioRecord? = null
    private var echo: AcousticEchoCanceler? = null
    private var aec = false
    private var frame = ByteArray(640) // 16 kHz, mono PCM16, 20 ms
    private var filled = 0
    private var lastInput = 0L
    private var nextStatus = 0L
    // Bound capture even if the Flutter engine stalls or loses its handler.
    @Volatile private var lastAck = 0L
    val ack = object : Result {
        override fun success(result: Any?) { lastAck = SystemClock.elapsedRealtime() }
        override fun error(code: String, message: String?, details: Any?) = Unit
        override fun notImplemented() = Unit
    }

    private var output: AudioTrack? = null
    private val queue = ArrayDeque<ByteArray>()
    private var queued = 0
    private var offset = 0
    private var submitted = 0L
    private var played = 0L
    private var advancedAt = 0L
    private var muteUntil = 0L
    private val drains = mutableListOf<Result>()

    private fun createInput(): AudioRecord {
        val channels = AudioFormat.CHANNEL_IN_MONO
        val pcm = AudioFormat.ENCODING_PCM_16BIT
        val size = AudioRecord.getMinBufferSize(16000, channels, pcm)
        check(size > 0)
        for (source in listOf(MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC)) {
            val input = try {
                AudioRecord(source, 16000, channels, pcm, maxOf(size, 640 * 8))
            } catch (_: IllegalArgumentException) { continue }
            if (input.state == AudioRecord.STATE_INITIALIZED) return input
            input.release()
        }
        error("unavailable")
    }

    private fun createOutput(): AudioTrack {
        val channels = AudioFormat.CHANNEL_OUT_MONO
        val pcm = AudioFormat.ENCODING_PCM_16BIT
        val size = AudioTrack.getMinBufferSize(24000, channels, pcm)
        check(size > 0)
        val track = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(AudioFormat.Builder().setSampleRate(24000)
                .setChannelMask(channels).setEncoding(pcm).build())
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(maxOf(4800, size))
            .build()
        output = track
        if (Build.VERSION.SDK_INT >= 31) runCatching { track.setStartThresholdInFrames(480) }
        return track
    }

    fun open() {
        if (cancelled) return
        try {
            val input = createInput()
            recorder = input
            if (cancelled) return
            aec = runCatching {
                echo = AcousticEchoCanceler.create(input.audioSessionId)
                echo?.setEnabled(true)
                echo?.enabled == true
            }.getOrDefault(false)
            if (cancelled) return
            input.startRecording()
            check(input.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            lastInput = SystemClock.elapsedRealtime()
            lastAck = lastInput
            emit(this, "ready", aec)
            worker.post(this)
        } catch (_: SecurityException) {
            fail("permission")
        } catch (_: Exception) {
            fail("unavailable")
        }
    }

    override fun run() {
        if (cancelled) return
        try {
            val input = recorder ?: return
            val now = SystemClock.elapsedRealtime()
            if (now - lastAck > 3000) return fail("canceled")
            if (queued != 0 || submitted > played) pumpPlayback(now)
            val size = input.read(frame, filled, frame.size - filled, AudioRecord.READ_NON_BLOCKING)
            check(size >= 0 && now - lastInput < 2500)
            filled += size
            if (filled == frame.size) {
                if (Build.VERSION.SDK_INT >= 29 && now >= nextStatus) {
                    nextStatus = now + 200
                    if (input.activeRecordingConfiguration?.isClientSilenced == true) return fail("busy")
                }
                if (!aec && now < muteUntil) frame.fill(0)
                emit(this, "frame", frame)
                frame = ByteArray(640)
                filled = 0
                lastInput = now
            }
            worker.postDelayed(this, if (size > 0) 1L else 6L)
        } catch (_: SecurityException) {
            fail("permission")
        } catch (_: Exception) {
            fail("unavailable")
        }
    }

    fun play(pcm: ByteArray, reply: Result) {
        if (!cancelled && pcm.isNotEmpty()) {
            if (queued + pcm.size > 48_000 * 60) {
                fail("overflow")
            } else {
                if (queued == 0 && played == submitted) advancedAt = SystemClock.elapsedRealtime()
                queue.add(pcm)
                queued += pcm.size
            }
        }
        reply.success(null)
    }

    private fun pumpPlayback(now: Long) {
        val track = output ?: createOutput()
        if (track.playState != AudioTrack.PLAYSTATE_PLAYING) track.play()
        if (queued != 0) {
            val bytes = queue.first
            val sent = track.write(bytes, offset, bytes.size - offset, AudioTrack.WRITE_NON_BLOCKING)
            check(sent >= 0)
            submitted += sent / 2
            queued -= sent
            offset += sent
            if (offset == bytes.size) {
                queue.removeFirst()
                offset = 0
            }
        }
        val head = track.playbackHeadPosition.toLong() and 0xffffffffL
        if (head != played) advancedAt = now
        played = head
        check(now - advancedAt < 3000)
        // Include the hardware speaker tail in the half-duplex echo guard.
        muteUntil = now + 200
        if (queued == 0 && played >= submitted) completeDrains()
    }

    fun drain(reply: Result) {
        if (cancelled || (queued == 0 && played >= submitted)) reply.success(null)
        else drains.add(reply)
    }

    private fun completeDrains() {
        drains.forEach { it.success(null) }
        drains.clear()
    }

    fun interrupt(reply: Result? = null) {
        val track = output
        output = null
        if (track != null) {
            runCatching { track.pause() }
            runCatching { track.flush() }
            runCatching { track.release() }
        }
        queue.clear()
        offset = 0
        queued = 0
        submitted = 0
        played = 0
        completeDrains()
        reply?.success(null)
    }

    private fun fail(reason: String) {
        release()
        emit(this, "error", reason)
    }

    fun release() {
        cancelled = true
        worker.removeCallbacks(this)
        runCatching { recorder?.stop() }
        runCatching { echo?.release() }
        runCatching { recorder?.release() }
        echo = null
        recorder = null
        interrupt()
    }
}
