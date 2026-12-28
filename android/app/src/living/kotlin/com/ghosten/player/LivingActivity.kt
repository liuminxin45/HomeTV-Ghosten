package com.ghosten.player

import local.ghosten.trial.TrialLog
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.graphics.Bitmap
import android.graphics.Canvas
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import com.ghosten.videoplayer.PlayerViewPlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.android.TransparencyMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin

class LivingActivity : FlutterActivity() {
    private var followProof: FollowProof? = null
    private var launchChannel: MethodChannel? = null
    // Dynamic DUMP-only receiver. Never dispatch to Android's input manager.
    private var frames: MethodChannel? = null
    private var trial: MethodChannel? = null
    private val frameControl by lazy { LivingDiagnostics(this) { frames } }

    override fun onUserInteraction() {
        frameControl.userInput()
        super.onUserInteraction()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus) frameControl.cancel()
        super.onWindowFocusChanged(hasFocus)
    }

    private val player = PlayerViewPlugin()
    private val worker = Executors.newSingleThreadExecutor()
    private var names: LivingNames? = null
    private var preview: LivingPreview? = null
    private var vault: LivingVault? = null
    private var voice: LivingVoice? = null
    private var musicLogin: MusicWebLogin? = null
    private var musicShield = 0
    private var hadShield = false
    private val showMusic = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val host = this@LivingActivity
            val method = when (intent.action) {
                host.packageName + ".SHOW_MUSIC_QR" -> "showMusicQr"
                host.packageName + ".SHOW_MUSIC_PHONE" -> "showMusicPhone"
                else -> return
            }
            if (intent.`package` != host.packageName ||
                !host.hasWindowFocus() || host.isFinishing || host.isDestroyed || musicShield != 0) return
            val audio = host.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
            if (audio.isMusicActive || audio.getStreamVolume(android.media.AudioManager.STREAM_MUSIC) != 0) return
            launchChannel?.invokeMethod(method, null)
        }
    }
    private fun protectQr(id: Int): Boolean {
        val flag = android.view.WindowManager.LayoutParams.FLAG_SECURE
        if (id > 0 && !isFinishing && !isDestroyed) {
            if (musicShield == 0) hadShield = (window.attributes.flags and flag) != 0
            musicShield = id
            window.addFlags(flag)
        } else if (id < 0 && musicShield == -id) {
            musicShield = 0
            if (!hadShield) window.clearFlags(flag)
        }
        return id > 0 && musicShield == id
    }

    // Direct SurfaceFlinger presentation avoids copying a full-screen texture via
    // the Android view hierarchy. Keep the overlay transparent for Media3 below.
    override fun getRenderMode() = RenderMode.surface
    override fun getTransparencyMode() = TransparencyMode.transparent

    private var youtube: MethodChannel? = null
    private var youtubeResult: MethodChannel.Result? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != YouTubePlayerActivity.REQUEST) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = youtubeResult
        youtubeResult = null
        result?.success(mapOf(
            "code" to (data?.getIntExtra("code", -1) ?: -1),
            "verified" to (data?.getBooleanExtra("verified", false) ?: false),
            "position" to (data?.getIntExtra("position", 0) ?: 0),
            "duration" to (data?.getIntExtra("duration", 0) ?: 0),
            "cursor" to data?.getIntExtra("cursor", -1),
            "top" to (data?.getBooleanExtra("top", false) ?: false),
            "advance" to (data?.getBooleanExtra("advance", false) ?: false),
            "full" to (data?.getBooleanExtra("full", false) ?: false),
            "marks" to data?.getIntArrayExtra("marks")?.toList()
        ))
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // Calling super here would register every upstream plugin, including OTA dependencies.
        flutterEngine.plugins.add(player)
        flutterEngine.plugins.add(SharedPreferencesPlugin())
        flutterEngine.plugins.add(io.flutter.plugins.webviewflutter.WebViewFlutterPlugin())
        flutterEngine.plugins.add(io.flutter.plugins.webview_cookie_manager.WebviewCookieManagerPlugin())
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        youtube = MethodChannel(messenger, "living/youtube").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method != "play") result.notImplemented()
                else if (youtubeResult != null || !hasWindowFocus()) result.error("inactive", null, null)
                else {
                    youtubeResult = result
                    try {
                        val next = Intent(this, YouTubePlayerActivity::class.java)
                            .putExtra("id", call.argument<String>("id"))
                            .putExtra("port", call.argument<Int>("port") ?: 0)
                            .putExtra("start", call.argument<Int>("start") ?: 0)
                            .putExtra("silent", call.argument<Boolean>("silent") == true)
                            .putExtra("full", call.argument<Boolean>("full") == true)
                            .putExtra("more", call.argument<Boolean>("more") == true)
                        next.putStringArrayListExtra("ids",ArrayList(call.argument<List<String>>("ids").orEmpty()))
                            .putStringArrayListExtra("titles",ArrayList(call.argument<List<String>>("titles").orEmpty()))
                            .putIntegerArrayListExtra("starts",ArrayList(call.argument<List<Int>>("starts").orEmpty()))
                        val covers = Bundle()
                        var bytes = 0
                        call.argument<Map<String, ByteArray>>("thumbs")?.forEach { (key, image) ->
                            if ((key.toIntOrNull() ?: -1) in 0..49 && image.size <= 49152 && bytes+image.size <= 196608) {
                                covers.putByteArray(key,image)
                                bytes += image.size
                            }
                        }
                        next.putExtra("thumbs",covers)
                        startActivityForResult(next, YouTubePlayerActivity.REQUEST)
                    } catch (_: Exception) {
                        youtubeResult = null
                        result.error("unavailable", null, null)
                    }
                }
            }
        }
        trial = MethodChannel(messenger, "living/trial",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "batch") result.success(TrialLog.batch(call.arguments))
                else result.notImplemented()
            }
        }
        frames = MethodChannel(messenger, "living/perf").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method != "silentFixture") {
                    result.notImplemented()
                } else if (call.arguments == true) {
                    val audio = getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
                    val silent = frameControl.mayPlay() && hasWindowFocus() &&
                        audio.getStreamVolume(android.media.AudioManager.STREAM_MUSIC) == 0
                    if (silent) System.setProperty("local.ghosten.fixture.silent", "1")
                    result.success(silent)
                } else {
                    System.clearProperty("local.ghosten.fixture.silent")
                    result.success(true)
                }
            }
        }
        val musicFilter = IntentFilter("$packageName.SHOW_MUSIC_QR").apply {
            addAction("$packageName.SHOW_MUSIC_PHONE")
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(showMusic, musicFilter, "android.permission.DUMP", null, Context.RECEIVER_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(showMusic, musicFilter, "android.permission.DUMP", null)
        }
        val filter = IntentFilter("$packageName.PROFILE")
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(frameControl, filter, "android.permission.DUMP", null, Context.RECEIVER_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(frameControl, filter, "android.permission.DUMP", null)
        }
        names = LivingNames(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        preview = LivingPreview(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        vault = LivingVault(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        followProof = FollowProof(this, flutterEngine.dartExecutor.binaryMessenger)
        voice = LivingVoice(this, flutterEngine.dartExecutor.binaryMessenger)
        musicLogin = MusicWebLogin(this, messenger)
        launchChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "living/launch")
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    when (call.method) {
                        "musicShield" -> result.success(protectQr((call.arguments as? Int) ?: 0))
                        "visualRoot" -> result.success(noBackupFilesDir.absolutePath)
                        "open" -> result.success(openTvApp(call.arguments as? String))
                        "apps" -> worker.execute {
                            val apps = runCatching { tvApps() }.getOrDefault(emptyList())
                            runOnUiThread { result.success(apps) }
                        }
                        else -> result.notImplemented()
                    }
                }
            }
    }

    private fun openTvApp(target: String?): Boolean {
        if (target.isNullOrBlank() || target == packageName) return false
        return try {
            val intent = packageManager.getLeanbackLaunchIntentForPackage(target) ?: return false
            if (intent.component?.packageName != target) return false
            startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun tvApps(): List<Map<String, Any>> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LEANBACK_LAUNCHER)
        return packageManager.queryIntentActivities(intent, 0).asSequence()
            .filter { it.activityInfo.exported && it.activityInfo.packageName != packageName }
            .distinctBy { it.activityInfo.packageName }.take(180).mapNotNull { info ->
                runCatching {
                    val icon = info.loadIcon(packageManager)
                    val bitmap = Bitmap.createBitmap(96,96,Bitmap.Config.ARGB_8888)
                    icon.setBounds(0,0,96,96)
                    icon.draw(Canvas(bitmap))
                    val bytes = ByteArrayOutputStream()
                    bitmap.compress(Bitmap.CompressFormat.PNG, 100, bytes)
                    bitmap.recycle()
                    mapOf("id" to info.activityInfo.packageName,
                        "name" to info.loadLabel(packageManager).toString(), "icon" to bytes.toByteArray())
                }.getOrNull()
            }.toList()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        if (requestCode == LivingVoice.REQUEST) voice?.permissionResult(grantResults)
        else super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onResume() {
        super.onResume()
        frameControl.resume()
        TrialLog.event("app","resume")
        voice?.resume()
    }

    override fun onPause() {
        frameControl.pause()
        TrialLog.event("app","pause")
        musicLogin?.pause()
        voice?.pause()
        super.onPause()
    }

    override fun onStop() {
        TrialLog.event("app","stop")
        voice?.stop()
        System.clearProperty("local.ghosten.fixture.silent")
        frames?.invokeMethod("effects", -1)
        super.onStop()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        frameControl.pause()
        if (frames != null) {
            unregisterReceiver(frameControl)
            unregisterReceiver(showMusic)
        }
        frames = null
        youtube?.setMethodCallHandler(null)
        youtube = null
        youtubeResult?.error("closed", null, null)
        youtubeResult = null
        trial?.setMethodCallHandler(null)
        trial = null
        musicLogin?.close()
        musicLogin = null
        voice?.close()
        voice = null
        followProof?.close()
        followProof = null
        worker.shutdownNow()
        preview?.close()
        preview = null
        names?.close()
        names = null
        vault?.close()
        vault = null
        // The pinned player registers an application callback but only removes
        // it for configuration changes. Android may destroy a playing route.
        application.unregisterActivityLifecycleCallbacks(player)
        player.onMethodCall(MethodCall("dispose", null), object : MethodChannel.Result {
            override fun success(result: Any?) = Unit
            override fun error(code: String, message: String?, details: Any?) = Unit
            override fun notImplemented() = Unit
        })
        launchChannel?.setMethodCallHandler(null)
        launchChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
