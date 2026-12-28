package com.ghosten.player

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel
import local.ghosten.trial.TrialLog

/** Registered only on a live Activity and protected by DUMP. Every command
 * and every step of a burst is revocable before delivery to this isolate. */
internal class LivingDiagnostics(
    private val activity: Activity,
    private val channel: () -> MethodChannel?
) : BroadcastReceiver() {
    private val main = Handler(Looper.getMainLooper())
    private val audio = activity.getSystemService(AudioManager::class.java)
    private val power = activity.getSystemService(PowerManager::class.java)
    private var owner: String? = null
    private var deadline = 0L
    private var born = 0L
    private var lastInput = -120000L
    private var playing = false
    private var pending: PendingResult? = null
    private var resumed = false

    private fun safe() = resumed && !activity.isFinishing && !activity.isDestroyed &&
        (android.os.Build.VERSION.SDK_INT < 24 || !activity.isInPictureInPictureMode) &&
        activity.hasWindowFocus() && power.isInteractive &&
        SystemClock.elapsedRealtime() - lastInput >= 120000 &&
        audio.getStreamVolume(AudioManager.STREAM_MUSIC) == 0 && !audio.isMusicActive

    private fun valid() = owner != null && SystemClock.elapsedRealtime() < deadline && safe()
    fun mayPlay() = playing && valid()
    fun resume() { resumed = true }
    fun pause() { resumed = false; cancel() }
    fun userInput() {
        lastInput = SystemClock.elapsedRealtime()
        cancel()
    }

    private val watch = object : Runnable {
        override fun run() {
            if (valid()) main.postDelayed(this, 250) else cancel()
        }
    }

    fun cancel(completed: Boolean = false) {
        if (owner == null) return
        ExploreProof.clear()
        owner = null
        playing = false
        main.removeCallbacksAndMessages(null)
        pending?.finish()
        pending = null
        channel()?.invokeMethod("revoke", null)
        TrialLog.event("lab", "session", if (completed) "ok" else "cancel",
            SystemClock.elapsedRealtime() - born)
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (!isOrderedBroadcast || intent.action != "${activity.packageName}.PROFILE") return
        resultCode = 0
        val token = intent.getStringExtra("lease")?.takeIf { it.matches(Regex("[a-f0-9]{32}")) } ?: return
        val op = intent.getStringExtra("op") ?: return
        val value = intent.getStringExtra("arg") ?: return
        val perf = channel() ?: return
        val now = SystemClock.elapsedRealtime()
        if (op == "begin") {
            if (owner != null || !safe()) {
                TrialLog.event("lab", "guard", "skip")
                return
            }
            born = now
            owner = token
            TrialLog.event("lab", "session", "start")
            main.postDelayed(watch, 250)
        } else if (owner != token) return
        if (op == "end") {
            cancel(completed = true)
            resultCode = 320
            return
        }
        if ((op != "begin" && !valid()) || pending != null) {
            cancel()
            return
        }
        deadline = minOf(now + 9000L, born + 240000L)
        val arg = value.toIntOrNull()
        when {
            op == "begin" || op == "ping" -> Unit
            playing -> return
            op == "explore" && value in setOf("locate", "open", "saved", "image", "want", "retry", "state") -> {
                ExploreProof.clear()
                val reply = goAsync()
                pending = reply
                perf.invokeMethod("exploreReview",value,object:MethodChannel.Result{
                    override fun success(result:Any?){
                        if(pending !== reply || owner != token) return
                        if(!valid()) return cancel()
                        val status = when {
                            result == true -> "ok"
                            value == "image" && result is ByteArray && result.size in 1024..8500000 -> {
                                ExploreProof.save(token, result)
                                "image"
                            }
                            value == "state" && result is String && result.matches(Regex("[a-z]{1,16}")) -> result
                            else -> return cancel()
                        }
                        pending=null
                        reply.resultCode=320
                        reply.resultData="review=$status"
                        reply.finish()
                    }
                    override fun error(code:String,message:String?,details:Any?){ if(pending===reply) cancel() }
                    override fun notImplemented()=error("",null,null)
                })
                return
            }
            op == "sample" && arg in setOf(63, 79, 95, 111, 127) -> {
                playing = true
                perf.invokeMethod("playbackBenchmark", arg)
            }
            op == "effect" && arg != null && (arg in -1..15 || arg == 31 || arg == 47) ->
                perf.invokeMethod("effects", arg)
            op == "keys" && value.matches(Regex("4|23|(?:19|20|21|22)(?:,(?:19|20|21|22)){0,15}")) -> {
                val reply = goAsync()
                pending = reply
                val keys = value.split(',').map { it.toInt() }
                val start = SystemClock.uptimeMillis()
                fun dispatch(i: Int) {
                    if (pending !== reply || owner != token) return
                    if (!valid()) return cancel()
                    perf.invokeMethod("labKey", keys[i], object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            if (pending !== reply || owner != token) return
                            if (result != true || !valid()) return cancel()
                            if (i < keys.lastIndex) {
                                main.postDelayed({ dispatch(i + 1) }, 40)
                            } else {
                                pending = null
                                reply.resultCode = 320
                                reply.resultData = "qa=$start"
                                reply.finish()
                            }
                        }
                        override fun error(code: String, message: String?, details: Any?) {
                            if (pending === reply) cancel()
                        }
                        override fun notImplemented() = error("", null, null)
                    })
                }
                dispatch(0)
                return
            }
            else -> return
        }
        resultCode = 320
    }
}
