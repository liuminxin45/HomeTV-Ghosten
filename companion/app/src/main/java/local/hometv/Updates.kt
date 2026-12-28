package local.hometv

import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.media.AudioManager
import android.os.Build
import android.os.PowerManager
import local.ghosten.trial.TrialLog
import android.os.SystemClock
import java.io.File
import java.util.concurrent.CancellationException
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

private val Target.channel: Int get() = when (this) {
    Target.SELF -> 1
    Target.LIVING -> 2
    Target.PLAYER -> 3
}

private class UpdateTrace(private val automatic: Boolean) {
    val id: String = java.util.UUID.randomUUID().toString().replace("-", "").take(16)
    private val auto = if (automatic) 1 else 0
    private var metrics = mapOf<String,Number>("automatic" to auto)
    private var stage = "check"
    private var began = SystemClock.elapsedRealtime()
    private var finished = false
    fun begin(action: String, target: Target, bytes: Long? = null) {
        stage = action
        began = SystemClock.elapsedRealtime()
        finished = false
        metrics = mapOf("automatic" to auto,"target" to target.channel)
        if (bytes != null) metrics = metrics + ("bytes" to bytes)
    }
    fun end(status: String, extra: Map<String,Number> = emptyMap()) {
        if (finished) return
        finished = true
        TrialLog.event("update", stage, status, SystemClock.elapsedRealtime() - began, metrics+extra,id)
    }
}

private fun Context.installRecorded(target: String, status: Int) {
    val channel = Target.entries.firstOrNull { it.name == target }?.channel ?: return
    val elapsed = System.currentTimeMillis() - prefs.getLong("ota_time", 0)
    val trace = prefs.getString("ota_trace", null)
    val result = when(status) {
        PackageInstaller.STATUS_SUCCESS -> "ok"
        PackageInstaller.STATUS_PENDING_USER_ACTION -> "warn"
        PackageInstaller.STATUS_FAILURE_ABORTED -> "cancel"
        else -> "error"
    }
    val data = mutableMapOf<String,Number>(
        "target" to channel, "automatic" to if (prefs.getBoolean("ota_auto", true)) 1 else 0
    )
    if (status >= 0) data["code"] = status
    TrialLog.event("update", "install", result, elapsed.takeIf { it in 0..604800000L }, data, trace)
}

private const val ACTION = "local.hometv.INSTALL_RESULT"
private val lock = AtomicBoolean()
private val Context.prefs get() = getSharedPreferences("updates", Context.MODE_PRIVATE)
private val Context.auto get() = prefs.getBoolean("auto", true)

internal fun canAutomate(target: Target, installer: String?, owner: String?, refused: Boolean): Boolean =
    !refused && (target == Target.SELF || (owner ?: installer) == Target.SELF.id)

internal val Target.title get() = when (this) {
    Target.SELF -> "更新助手"
    Target.PLAYER -> "Ghosten Player"
    Target.LIVING -> "Ghosten 客厅版"
}

internal fun checkOrder(explicitLiving: Boolean) =
    if (explicitLiving) listOf(Target.LIVING) else listOf(Target.LIVING, Target.SELF, Target.PLAYER)

internal fun installAction(target: Target, automatic: Boolean): Int =
    if (target == Target.LIVING && !automatic) PackageInstaller.SessionParams.USER_ACTION_REQUIRED
    else PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED

class Updates(context: Context) {
    private val app = context.applicationContext
    private val pm = app.packageManager
    private val packages = Packages(app)
    private val prefs = app.prefs

    fun run(automatic: Boolean, explicitLiving: Boolean = false, active: () -> Boolean): String {
        require(!automatic || !explicitLiving)
        fun ready() = active() && (!automatic || app.auto) && !Thread.currentThread().isInterrupted
        val trace = UpdateTrace(automatic)
        if (!lock.compareAndSet(false, true)) {
            trace.end("skip")
            return "正在检查更新"
        }
        try {
            if (!ready()) return ""
            val prior = prefs.getInt("ota_id", -1)
            if (prior >= 0) {
                val pending = pm.packageInstaller.getSessionInfo(prior)
                if (pending != null && pending.installerPackageName == app.packageName) {
                    if (pending.isActive || System.currentTimeMillis() - prefs.getLong("ota_time",0) < 300_000L)
                        return "正在等待系统完成安装"
                    pm.packageInstaller.abandonSession(prior)
                }
                prefs.edit().remove("ota_id").apply()
            }
            var status = if (explicitLiving) "客厅版无需升级" else "已连接群晖，暂无可用更新"
            for (target in checkOrder(explicitLiving)) {
                if (!ready()) return ""
                trace.begin("check",target)
                try {
                    val current = packages.installed(target)
                    if (current == 0L && !explicitLiving) {
                        trace.end("skip")
                        if (target == Target.PLAYER) status = "尚未安装 Ghosten Player"
                        continue
                    }
                    val release = if (target == Target.LIVING) packages.bundled() else packages.latest(target)
                    if (release == null) {
                        trace.end("skip")
                        continue
                    }
                    trace.end("ok", mapOf("installed" to current, "offered" to release.code))
                    if (current >= release.code) continue
                    if (!pm.canRequestPackageInstalls()) {
                        trace.begin("submit", target)
                        trace.end("skip")
                        return "请在电视设置中允许更新助手安装应用"
                    }
                    if (automatic && !permitted(release)) {
                        trace.begin("submit",target)
                        trace.end("skip")
                        status = "${target.title} ${release.name} 可用，请选择「检查更新」确认安装"
                        continue
                    }
                    trace.begin("download",target,release.size)
                    val file = packages.download(release, explicitLiving, ::ready)
                    trace.end("ok")
                    try {
                        trace.begin("submit",target)
                        submit(file, release, automatic, explicitLiving, trace.id, ::ready)
                        trace.end("ok")
                    } finally {
                        file.delete()
                    }
                    return "已提交${target.title} ${release.name} 安装请求"
                } catch (failure: Exception) {
                    trace.end(when (failure) {
                        is CancellationException -> "cancel"
                        is java.net.SocketTimeoutException -> "timeout"
                        else -> "error"
                    })
                    // A missing or incompatible local build must not disable the two LAN channels.
                    if (target != Target.LIVING || failure is CancellationException) throw failure
                    status = "客厅版安装未完成，请检查应用签名、安装权限和存储空间"
                    continue
                }
            }
            return status
        } catch (_: CancellationException) {
            return ""
        } catch (e: Exception) {
            if (!ready()) return ""
            trace.end("error")
            return when (e) {
                is java.io.IOException -> "暂时无法连接群晖，请检查网络和更新服务"
                is SecurityException -> "请检查电视的安装权限"
                else -> "更新未完成，请检查安装包和版本信息"
            }
        } finally {
            lock.set(false)
            trace.end("skip")
        }
    }

    private fun permitted(release: Release): Boolean {
        val source = pm.getInstallSourceInfo(release.target.id)
        val owner = if (Build.VERSION.SDK_INT >= 34) source.updateOwnerPackageName else null
        val blocked = prefs.getLong("blocked_${release.target}", 0) == release.code
        return canAutomate(release.target, source.installingPackageName, owner, blocked)
    }

    private fun submit(file: File, release: Release, automatic: Boolean, explicitLiving: Boolean, trace: String, ready: () -> Boolean) {
        val installer = pm.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(release.target.id)
            setSize(file.length())
            setRequireUserAction(installAction(release.target, automatic))
        }
        val id = installer.createSession(params)
        var committed = false
        try {
            installer.openSession(id).use { session ->
                session.openWrite("base.apk", 0L, file.length()).use { output ->
                    file.inputStream().use { release.copyVerified(it, output, ready) }
                    session.fsync(output)
                }
                val intent = Intent(app, InstallResult::class.java).setAction(ACTION)
                val result = PendingIntent.getBroadcast(app, id, intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
                release.requireUpgrade(packages.installed(release.target), explicitLiving)
                if (automatic && !permitted(release)) throw CancellationException()
                if (!ready()) throw CancellationException()
                check(prefs.edit().putInt("ota_id", id).putLong("ota_time", System.currentTimeMillis())
                    .putString("ota_target", release.target.name).putLong("ota_code", release.code)
                    .putBoolean("ota_auto", automatic).putString("ota_trace",trace).commit())
                if (!ready()) throw CancellationException()
                session.commit(result.intentSender)
                committed = true
            }
        } finally {
            if (!committed) {
                if (prefs.getInt("ota_id", -1) == id) prefs.edit().remove("ota_id").apply()
                runCatching { installer.abandonSession(id) }
            }
        }
    }
}

class InstallResult : BroadcastReceiver() {
    @Suppress("DEPRECATION")
    override fun onReceive(context: Context, intent: Intent) {
        val prefs = context.prefs
        if (intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            if (prefs.getString("ota_target", "") == Target.SELF.name && prefs.contains("ota_id")) {
                context.installRecorded(Target.SELF.name, PackageInstaller.STATUS_SUCCESS)
                prefs.edit().remove("ota_id").apply()
            }
            IdleCheck.schedule(context)
            return
        }
        if (intent.action != ACTION) return
        val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        if (id < 0 || prefs.getInt("ota_id", -2) != id) return
        val target = prefs.getString("ota_target", "") ?: return
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        context.installRecorded(target, status)
        val screen = MainActivity.current
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            if (!prefs.getBoolean("ota_auto", true) && screen != null && confirm != null &&
                runCatching { screen.startActivity(confirm) }.isSuccess) return
            // Never bring up a dialog from an idle check.
            runCatching { context.packageManager.packageInstaller.abandonSession(id) }
        }
        val ok = status == PackageInstaller.STATUS_SUCCESS
        val edit = prefs.edit().remove("ota_id")
        if (ok) edit.remove("blocked_$target")
        else edit.putLong("blocked_$target", prefs.getLong("ota_code", 0))
        val message = when {
            ok && target == Target.LIVING.name -> "Ghosten 客厅版已安装"
            ok -> "更新已安装"
            target == Target.LIVING.name -> "客厅版安装未完成，可在助手中手动重试"
            else -> "安装未完成，请选择「检查更新」重试"
        }
        if (screen == null && !prefs.getBoolean("ota_auto", true)) edit.putString("ota_note", message)
        edit.apply()
        screen?.showResult(message)
    }
}

class IdleCheck : JobService() {
    companion object {
        private const val JOB = 18765
        private val executor = Executors.newSingleThreadExecutor()
        fun schedule(context: Context) {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            if (!context.auto) {
                scheduler.cancel(JOB)
            } else if (scheduler.getPendingJob(JOB) == null) {
                val result = scheduler.schedule(JobInfo.Builder(JOB, ComponentName(context, IdleCheck::class.java))
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setRequiresDeviceIdle(true)
                    .setPeriodic(6 * 60 * 60_000L).setPersisted(true).build())
                if (result != JobScheduler.RESULT_SUCCESS) TrialLog.event("update", "check", "warn", metrics = mapOf("automatic" to 1, "code" to result))
            }
        }
    }

    @Volatile private var task: JobParameters? = null
    private fun idle() = auto && !getSystemService(PowerManager::class.java).isInteractive &&
        !getSystemService(AudioManager::class.java).isMusicActive

    override fun onStartJob(params: JobParameters): Boolean {
        if (!idle()) return false
        task = params
        executor.execute {
            try {
                Updates(this).run(true) { task === params && idle() }
            } finally {
                mainExecutor.execute {
                    if (task === params) {
                        task = null
                        jobFinished(params, false)
                    }
                }
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        task = null
        return false
    }
}
