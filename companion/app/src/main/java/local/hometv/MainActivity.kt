package local.hometv

import local.ghosten.trial.TrialLog

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowInsets
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.util.concurrent.Executors
import java.util.concurrent.Future
import kotlin.math.roundToInt

class MainActivity : Activity() {
    companion object {
        var current: MainActivity? = null
    }

    private val prefs by lazy { getSharedPreferences("updates", MODE_PRIVATE) }
    private val packages by lazy { Packages(this) }
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var task: Future<*>? = null
    private var automatic = false
    @Volatile private var generation = 0L
    private var resultRevision = 0L
    private val enabled get() = prefs.getBoolean("auto", true)
    private val idle = Runnable { if (enabled && current === this) checkUpdates(true) }
    private lateinit var versions: TextView
    private lateinit var status: TextView
    private lateinit var toggle: Button
    private lateinit var installLiving: Button
    private lateinit var openLiving: Button
    private lateinit var openPlayer: Button
    private val bundled by lazy { runCatching { packages.bundled() }.getOrNull() }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = FrameLayout(this).apply { setBackgroundColor(Color.rgb(16, 19, 24)) }
        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val width = minOf(dp(510), resources.displayMetrics.widthPixels - dp(72))
        root.addView(column, FrameLayout.LayoutParams(width, -2, Gravity.CENTER))

        fun line(size: Float, color: Int) = TextView(this).apply {
            textSize = size
            setTextColor(color)
            column.addView(this, LinearLayout.LayoutParams(-1, -2))
        }
        fun action(label: String, click: () -> Unit) = Button(this).apply {
            text = label
            textSize = 19f
            isAllCaps = false
            isFocusable = true
            gravity = Gravity.CENTER_VERTICAL or Gravity.START
            setPadding(dp(24), 0, dp(24), 0)
            stateListAnimator = null
            fun paintFocus(focused: Boolean) {
                background = GradientDrawable().apply {
                    cornerRadius = dp(14).toFloat()
                    setColor(if (focused) Color.rgb(222, 238, 255) else Color.rgb(36, 42, 51))
                }
                setTextColor(if (focused) Color.rgb(13, 32, 51) else Color.WHITE)
            }
            paintFocus(false)
            setOnFocusChangeListener { _, focused -> paintFocus(focused) }
            setOnClickListener { click() }
            column.addView(this, LinearLayout.LayoutParams(-1, dp(50)).apply { topMargin = dp(8) })
        }

        line(31f, Color.WHITE).apply {
            text = "更新助手"
            typeface = Typeface.DEFAULT_BOLD
        }
        versions = line(16f, Color.rgb(171, 184, 201)).apply {
            setPadding(0, dp(6), 0, dp(18))
        }
        openLiving = action("打开 Ghosten 客厅版") { launch(Target.LIVING) }
        installLiving = action("安装 Ghosten 客厅版") { requestLiving() }
        openPlayer = action("打开 Ghosten Player") { launch(Target.PLAYER) }
        action("检查更新") { checkUpdates(false) }
        toggle = action("") {
            prefs.edit().putBoolean("auto", !enabled).apply()
            IdleCheck.schedule(this)
            scheduleIdle()
            refresh()
            status.text = if (enabled) "空闲时自动检查更新" else "已关闭自动更新"
        }
        status = line(16f, Color.rgb(171, 208, 242)).apply {
            text = originLabel()
            setPadding(0, dp(15), 0, 0)
            setLines(2)
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        setContentView(root)
        window.insetsController?.hide(WindowInsets.Type.systemBars())
        refresh()
        primaryAction().requestFocus()
        IdleCheck.schedule(this)
    }

    @Suppress("DEPRECATION")
    private fun refresh() {
        fun version(target: Target) = try {
            if (packages.installed(target) == 0L) "未安装"
            else packageManager.getPackageInfo(target.id, 0).versionName ?: "未知版本"
        } catch (_: Exception) { "校验失败" }
        val installed = runCatching { packages.installed(Target.LIVING) }.getOrDefault(-1L)
        val offered = bundled
        openLiving.visibility = if (installed > 0L) View.VISIBLE else View.GONE
        installLiving.visibility = if (offered != null && installed in 0L until offered.code) View.VISIBLE else View.GONE
        installLiving.text = if (installed == 0L) "安装 Ghosten 客厅版" else "升级 Ghosten 客厅版至 ${offered?.name}"
        versions.text = "客厅版  ${version(Target.LIVING)}    官方版  ${version(Target.PLAYER)}    助手  ${version(Target.SELF)}"
        toggle.text = if (enabled) "自动更新    已开启" else "自动更新    已关闭"
    }

    private fun primaryAction() = listOf(openLiving, installLiving, openPlayer).first { it.visibility == View.VISIBLE }

    private fun originLabel() = bundled?.let { "助手内置客厅版 ${it.name}    更新来源    群晖 NAS" }
        ?: "更新来源    群晖 NAS"

    private fun requestLiving() {
        if (task != null) return
        if (!packageManager.canRequestPackageInstalls()) {
            showResult("允许助手安装应用后，请再次选择客厅版安装按钮")
            runCatching {
                startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
            }
            return
        }
        checkUpdates(auto = false, explicitLiving = true)
    }

    private fun launch(target: Target) {
        try {
            val intent = if (packages.installed(target) > 0)
                packageManager.getLeanbackLaunchIntentForPackage(target.id) else null
            if (intent != null) startActivity(intent) else showResult("未找到 ${target.title} 电视入口")
        } catch (_: Exception) { showResult("无法打开 ${target.title}，请检查安装版本及签名") }
    }

    fun showResult(message: String) {
        resultRevision++
        status.text = message
        refresh()
    }

    private fun scheduleIdle(delay: Long = 20_000L) {
        main.removeCallbacks(idle)
        if (enabled && current === this) main.postDelayed(idle, delay)
    }

    private fun cancelCheck() {
        generation++
        task?.cancel(true)
        task = null
        automatic = false
        status.text = originLabel()
    }

    private fun checkUpdates(auto: Boolean, explicitLiving: Boolean = false) {
        if (task != null) return
        val token = ++generation
        val revision = resultRevision
        automatic = auto
        main.removeCallbacks(idle)
        status.text = if (explicitLiving) "正在校验客厅版安装包…" else "正在检查更新…"
        task = worker.submit {
            val message = try {
                Updates(applicationContext).run(auto, explicitLiving) { generation == token }
            } catch (_: Exception) {
                "检查未完成，请确认群晖更新服务已启动"
            }
            main.post {
                if (token == generation && current === this) {
                    task = null
                    automatic = false
                    if (resultRevision == revision) showResult(message)
                    scheduleIdle(300_000L)
                }
            }
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (automatic) cancelCheck()
        scheduleIdle()
        return super.dispatchKeyEvent(event)
    }

    override fun onResume() {
        super.onResume()
        TrialLog.event("app","resume")
        current = this
        refresh()
        prefs.getString("ota_note", null)?.let {
            status.text = it
            prefs.edit().remove("ota_note").apply()
        }
        if (currentFocus == null) primaryAction().requestFocus()
        scheduleIdle()
    }

    override fun onPause() {
        TrialLog.event("app","pause")
        if (current === this) current = null
        main.removeCallbacks(idle)
        if (task != null) cancelCheck()
        super.onPause()
    }

    override fun onStop() {
        TrialLog.event("app","stop")
        super.onStop()
    }

    override fun onDestroy() {
        worker.shutdownNow()
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }
}
