package local.ghosten.lab

import android.Manifest
import android.app.ActivityManager
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.media.AudioManager
import android.media.ImageReader
import android.net.Uri
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.view.Display
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.renderer.FlutterRenderer
import io.flutter.plugin.common.MethodChannel
import java.io.FileNotFoundException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** No Activity, Window, Flutter plugins, disk capture or OS event injection.
 * A shell-only one-request pipe is the entire external surface. */
class LabProvider : ContentProvider() {
    private val main = Handler(Looper.getMainLooper())
    private val busy = AtomicBoolean()
    private var session: Session? = null // main looper only
    private val app get() = requireNotNull(context).applicationContext

    override fun onCreate() = true
    override fun getType(uri: Uri): String? = null
    override fun query(uri: Uri, p: Array<out String>?, s: String?, a: Array<out String>?, o: String?): Cursor? = null
    override fun insert(uri: Uri, v: ContentValues?): Uri? = null
    override fun delete(uri: Uri, s: String?, a: Array<out String>?) = 0
    override fun update(uri: Uri, v: ContentValues?, s: String?, a: Array<out String>?) = 0

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (Build.VERSION.SDK_INT < 34 || Binder.getCallingUid() != 2000 || app.checkCallingPermission(Manifest.permission.DUMP) !=
            PackageManager.PERMISSION_GRANTED) throw SecurityException()
        val address = if (app.packageName == "local.ghosten.lab") "local.ghosten.lab.control" else "local.ghosten.living.lab"
        val request = Regex("content://${Regex.escape(address)}/v1/([a-f0-9]{32})/(probe|start|stop|image|k19|k20|k21|k22|k4)")
            .matchEntire(uri.toString()) ?: throw FileNotFoundException()
        val (token, op) = request.destructured
        if (mode != "r" || !busy.compareAndSet(false, true)) throw FileNotFoundException()
        try {
            return openPipeHelper(uri, "application/octet-stream", null, token) { pipe, _, _, _, _ ->
                try {
                    ParcelFileDescriptor.AutoCloseOutputStream(pipe).use { it.write(execute(token, op)) }
                } finally { busy.set(false) }
            }
        } catch (e: Exception) {
            busy.set(false)
            throw e
        }
    }

    private fun safe(): Boolean {
        val audio = app.getSystemService(AudioManager::class.java)
        val info = ActivityManager.MemoryInfo()
        app.getSystemService(ActivityManager::class.java).getMemoryInfo(info)
        return !info.lowMemory && info.availMem >= 320L * 1024 * 1024 &&
            audio.getStreamVolume(AudioManager.STREAM_MUSIC) == 0 && !audio.isMusicActive
    }

    // Probe the *private surface* separately from the ability to launch an
    // Activity on it. Never set AUTO_MIRROR, PUBLIC or PRESENTATION.
    private fun probe(): String {
        val secondary = app.packageManager.hasSystemFeature("android.software.activities_on_secondary_displays")
        val owned = runCatching {
            ImageReader.newInstance(64, 64, PixelFormat.RGBA_8888, 2).use { sink ->
                val vd = app.getSystemService(DisplayManager::class.java).createVirtualDisplay(
                    "GhostenLab", 64, 64, 160, sink.surface, DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY
                ) ?: return@use false
                try {
                    vd.display.displayId > Display.DEFAULT_DISPLAY && vd.display.flags and Display.FLAG_PRIVATE != 0
                } finally { vd.release() }
            }
        }.getOrDefault(false)
        return "probe ${if (secondary) 1 else 0} ${if (owned) 1 else 0}"
    }

    private fun execute(token: String, op: String): ByteArray {
        val done = CountDownLatch(1)
        var reply = "denied".toByteArray()
        fun finish(bytes: ByteArray) {
            if (done.count > 0) {
                reply = bytes
                done.countDown()
            }
        }
        fun abort() {
            if (session?.token == token) session?.close()
            finish("denied".toByteArray())
        }
        main.post {
            try {
                val active = session
                when {
                    active != null && active.token != token -> abort()
                    op == "stop" -> {
                        active?.close()
                        finish("stopped".toByteArray())
                    }
                    !safe() -> abort()
                    active == null && op == "probe" -> finish(probe().toByteArray())
                    active == null && op == "start" -> {
                        val next = Session(token)
                        session = next
                        next.start { ok ->
                            if (ok && session === next) finish("ready".toByteArray())
                            else abort()
                        }
                    }
                    active == null || !active.valid() || ++active.total > 24 -> abort()
                    op == "image" || op.startsWith("k") -> {
                        active.last = SystemClock.elapsedRealtime()
                        val key = op.drop(1).toIntOrNull()
                        active.channel.invokeMethod(if (key == null) "snapshot" else "key", key, object : MethodChannel.Result {
                            override fun success(result: Any?) {
                                when {
                                    session !== active || !active.valid() -> abort()
                                    key != null && result == true -> finish("ok".toByteArray())
                                    key == null && result is ByteArray && result.size in 64..2400000 -> finish(result)
                                    else -> abort()
                                }
                            }
                            override fun error(code: String, message: String?, details: Any?) = abort()
                            override fun notImplemented() = abort()
                        })
                    }
                    else -> abort()
                }
            } catch (_: Throwable) { abort() }
        }
        if (!done.await(10, TimeUnit.SECONDS)) {
            main.post { abort() }
            return "timeout".toByteArray()
        }
        return reply
    }

    private inner class Session(val token: String) {
        private val born = SystemClock.elapsedRealtime()
        var last = born
        var total = 0
        private var engine: FlutterEngine? = null
        private var reader: ImageReader? = null
        lateinit var channel: MethodChannel
        fun valid(): Boolean {
            val now = SystemClock.elapsedRealtime()
            return now - born < 30000 && now - last < 12000 && runCatching { safe() }.getOrDefault(false)
        }
        private val tick = object : Runnable {
            override fun run() {
                if (session !== this@Session) return
                if (valid()) main.postDelayed(this, 500) else close()
            }
        }
        fun start(callback: (Boolean) -> Unit) {
            main.postDelayed(tick, 500)
            val sink = ImageReader.newInstance(960, 540, PixelFormat.RGBA_8888, 3)
            reader = sink
            sink.setOnImageAvailableListener({ src -> runCatching { src.acquireLatestImage()?.close() } }, main)
            val flutter = FlutterEngine(app, null, false)
            engine = flutter
            channel = MethodChannel(flutter.dartExecutor.binaryMessenger, "living/lab")
            channel.setMethodCallHandler { call, reply ->
                reply.success(null)
                last = SystemClock.elapsedRealtime()
                callback(call.method == "ready" && valid())
            }
            flutter.renderer.startRenderingToSurface(sink.surface, false)
            flutter.renderer.surfaceChanged(960, 540)
            flutter.renderer.setViewportMetrics(FlutterRenderer.ViewportMetrics().apply {
                width = 960
                height = 540
                devicePixelRatio = 1f
            })
            val entry = if (app.packageName == "local.ghosten.lab") DartExecutor.DartEntrypoint.createDefault()
                else DartExecutor.DartEntrypoint(FlutterInjector.instance().flutterLoader().findAppBundlePath(), "labMain")
            flutter.dartExecutor.executeDartEntrypoint(entry)
            flutter.lifecycleChannel.appIsResumed()
        }
        fun close() {
            if (session !== this) return
            session = null
            main.removeCallbacks(tick)
            runCatching { if (::channel.isInitialized) channel.setMethodCallHandler(null) }
            runCatching { engine?.renderer?.stopRenderingToSurface() }
            runCatching { engine?.destroy() }
            runCatching { reader?.close() }
        }
    }
}
