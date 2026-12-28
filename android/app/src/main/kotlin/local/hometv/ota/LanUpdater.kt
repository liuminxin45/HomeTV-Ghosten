package local.hometv.ota

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException

/**
 * HomeTV's PackageInstaller self-update flow, owned by a single Flutter engine.
 * Flutter tracks routes and idle time. Android owns the install permission,
 * signature checks and durable session state across process replacement.
 */
class LanUpdater(private val activity: Activity) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val lifecycle = (activity as LifecycleOwner).lifecycle
    private val prefs = activity.updatePrefs()
    private val supported = Build.VERSION.SDK_INT >= 31
    private val enabled get() = supported && prefs.getBoolean("auto", true)
    private val current = activity.installedVersion()
    @Suppress("DEPRECATION")
    private val version = activity.packageManager.getPackageInfo(activity.packageName, 0).versionName.orEmpty()

    private var available: Release? = null
    private var message = ""
    private var request: Job? = null
    private var automaticRequest = false

    private val observer = LifecycleEventObserver { _, event ->
        if (event == Lifecycle.Event.ON_PAUSE) request?.cancel()
    }

    init {
        activity.reconcileUpdate()
        lifecycle.addObserver(observer)
    }

    fun destroy() {
        lifecycle.removeObserver(observer)
        scope.cancel()
    }

    // All channel calls and lifecycle callbacks run on the platform thread.
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> Unit
            "setEnabled" -> {
                val enable = call.argument<Boolean>("enabled")
                    ?: return result.error("argument", "缺少 enabled", null)
                if (supported) prefs.edit().putBoolean("auto", enable).apply()
                if (automaticRequest && !enable) request?.cancel()
                if (request == null) {
                    message = ""
                    available = null
                }
            }
            "cancel" -> {
                if (automaticRequest || call.argument<Boolean>("manual") == true) request?.cancel()
            }
            "check", "install" -> {
                val checkOnly = call.method == "check"
                val automatic = checkOnly && call.argument<Boolean>("automatic") == true
                val manual = !checkOnly && call.argument<Boolean>("manual") == true
                if (request == null && activity.installState(current) != InstallState.SUBMITTED &&
                    (!automatic || enabled) && foreground()) {
                    automaticRequest = automatic
                    scope.launch {
                        request = coroutineContext[Job]
                        try {
                            update(automatic, manual, checkOnly)
                        } catch (_: CancellationException) {
                            message = ""
                        } catch (e: Exception) {
                            Log.w(OTA, "Update failed: ${e.javaClass.simpleName}", e)
                            available = null
                            message = when (e) {
                                is IOException -> "无法读取更新，请检查电脑服务、局域网和可用空间"
                                is ActivityNotFoundException, is SecurityException -> "系统未允许安装，请检查电视权限"
                                else -> "更新未完成，请检查版本和签名"
                            }
                        } finally {
                            request = null
                            automaticRequest = false
                            if (scope.isActive) result.success(status())
                        }
                    }
                    return
                }
            }
            else -> return result.notImplemented()
        }
        result.success(status())
    }

    private fun foreground() = !activity.isFinishing && !activity.isDestroyed &&
        lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
        (Build.VERSION.SDK_INT < 26 || !activity.isInPictureInPictureMode)

    private fun status(): Map<String, Any> {
        val state = activity.installState(current)
        val description = when {
            state == InstallState.SUBMITTED -> "正在安装已校验的更新…"
            message.isNotBlank() -> message
            state == InstallState.CONFIRM -> "系统要求确认，请选择手动安装"
            state == InstallState.FAILED -> "自动安装未完成，可选择手动安装"
            !supported -> "请在系统安装器确认"
            enabled -> "首页闲置 20 秒后检查，播放时暂停更新"
            else -> "自动更新已关闭"
        }
        return mapOf(
            "versionName" to version, "versionCode" to current,
            "supported" to supported, "enabled" to enabled,
            "busy" to (request != null || state == InstallState.SUBMITTED),
            "available" to (available != null), "latestName" to available?.name.orEmpty(),
            "state" to state.name, "message" to description, "server" to BASE
        )
    }

    private suspend fun update(automatic: Boolean, manual: Boolean, checkOnly: Boolean) {
        fun ready() = request?.isActive == true && foreground() && (!automatic || enabled)
        val selected = if (checkOnly) null else available
        message = "正在检查更新…"
        val release = selected ?: withContext(Dispatchers.IO) { activity.latest() }
        Log.i(OTA, "check automatic=$automatic current=$current latest=${release.code}")
        if (!ready()) throw CancellationException()
        if (release.code <= current) {
            available = null
            message = "已是最新版本"
            return
        }
        if (!automatic && checkOnly) {
            available = release
            message = "发现新版 ${release.name}，按确定下载"
            return
        }
        if (automatic) {
            val state = activity.installState(current)
            val sameTarget = prefs.getInt("target", 0) == release.code
            val newlyTrusted = Build.VERSION.SDK_INT >= 31 && !prefs.getBoolean("allowed", false) &&
                activity.packageManager.canRequestPackageInstalls()
            if (sameTarget && !newlyTrusted && (state == InstallState.CONFIRM || state == InstallState.FAILED)) {
                message = ""
                return
            }
        }

        available = null
        message = "正在下载并校验安装包…"
        val apk = withContext(Dispatchers.IO) { activity.download(release) }
        if (!ready()) throw CancellationException()
        message = ""
        if (Build.VERSION.SDK_INT >= 31 && !manual) {
            // submitUpdate checks readiness a second time after staging the file.
            activity.submitUpdate(apk, release.code, automatic, ::ready)
        } else if (!automatic) {
            startManualInstall(apk)
        }
    }

    private fun startManualInstall(apk: File) {
        if (Build.VERSION.SDK_INT >= 26 && !activity.packageManager.canRequestPackageInstalls()) {
            val permission = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + activity.packageName))
            if (permission.resolveActivity(activity.packageManager) != null) {
                activity.startActivity(permission)
                message = "允许 Ghosten Player 安装应用后，返回重新选择手动安装"
                return
            }
        }
        val uri = FileProvider.getUriForFile(activity, activity.packageName + ".updates", apk)
        activity.startActivity(Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
        message = "请在系统安装器确认"
    }
}
