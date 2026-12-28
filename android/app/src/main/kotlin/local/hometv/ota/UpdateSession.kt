package local.hometv.ota

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageInstaller.SessionParams
import android.os.Build
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File

private const val RESULT = "local.hometv.SELF_UPDATE_RESULT"
internal const val OTA = "HomeTV-OTA"
internal fun Context.updatePrefs() = getSharedPreferences("updates", Context.MODE_PRIVATE)

// A separate provider avoids merging the installer's private cache path with
// providers registered by other Flutter plugins.
class UpdateFileProvider : FileProvider()

@Suppress("DEPRECATION")
internal fun Context.installedVersion() = packageManager.getPackageInfo(packageName, 0).versionCode

internal enum class InstallState { NONE, SUBMITTED, CONFIRM, FAILED, APPLIED }

internal fun Context.installState(current: Int = installedVersion()): InstallState {
    val prefs = updatePrefs()
    val target = prefs.getInt("target", 0)
    if (target <= current) return InstallState.NONE
    val state = InstallState.values().find { it.name == prefs.getString("state", null) } ?: return InstallState.NONE
    if (state == InstallState.SUBMITTED &&
        System.currentTimeMillis() - prefs.getLong("submitted", 0) > 300_000) {
        val installer = packageManager.packageInstaller
        val id = prefs.getInt("session", -1)
        val info = if (id < 0) null else installer.getSessionInfo(id)
        // A killed process may leave a recorded attempt without a callback.
        // Never abandon another installer’s session or an active installation.
        if (info?.isActive == true) return state
        if (info?.installerPackageName == packageName && info.appPackageName == packageName) {
            runCatching { installer.abandonSession(id) }
                .onFailure { Log.w(OTA, "Could not discard inactive session $id", it) }
        }
        prefs.edit().putString("state", InstallState.FAILED.name).apply()
        return InstallState.FAILED
    }
    return state
}

// Update replaces the running process. The receiver and the next launch can both
// recover the outcome without holding a reference to the previous activity.
internal fun Context.reconcileUpdate() {
    val prefs = updatePrefs()
    val target = prefs.getInt("target", 0)
    val code = installedVersion()
    if (target in 1..code && prefs.getString("state", null) != InstallState.APPLIED.name) {
        Log.i(OTA, "installed version=$code previous=${prefs.getString("state", null)}")
        prefs.edit().putString("state", InstallState.APPLIED.name).apply()
    }
}

class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            context.reconcileUpdate()
            return
        }
        if (intent.action != RESULT) return
        val prefs = context.updatePrefs()
        val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        if (id < 0 || id != prefs.getInt("session", -1)) return
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        Log.i(OTA, "session=$id status=$status detail=${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}")
        if (status == PackageInstaller.STATUS_SUCCESS) {
            context.reconcileUpdate()
            return
        }
        if (prefs.getString("state", null) != InstallState.SUBMITTED.name) return
        val needsUi = status == PackageInstaller.STATUS_PENDING_USER_ACTION
        val state = if (needsUi) InstallState.CONFIRM else InstallState.FAILED
        prefs.edit().putString("state", state.name).commit()
        // Never open a confirmation screen from a background callback. Manual
        // installation starts a fresh, verified ACTION_VIEW flow in Settings.
        if (needsUi) runCatching { context.packageManager.packageInstaller.abandonSession(id) }
            .onFailure { Log.w(OTA, "Could not close session $id", it) }
    }
}

@RequiresApi(31)
internal suspend fun Context.submitUpdate(apk: File, code: Int, automatic: Boolean, ready: () -> Boolean) {
    val installer = packageManager.packageInstaller
    val params = SessionParams(SessionParams.MODE_FULL_INSTALL).apply {
        setAppPackageName(packageName)
        setSize(apk.length())
        setRequireUserAction(SessionParams.USER_ACTION_NOT_REQUIRED)
    }
    val id = installer.createSession(params)
    var submitted = false
    try {
        installer.openSession(id).use { session ->
            withContext(Dispatchers.IO) {
                session.openWrite("base.apk", 0, apk.length()).use { out ->
                    apk.inputStream().use { input ->
                        val buffer = ByteArray(65536)
                        while (true) {
                            ensureActive()
                            val n = input.read(buffer)
                            if (n < 0) break
                            out.write(buffer, 0, n)
                        }
                    }
                    session.fsync(out)
                }
            }
            if (!ready()) return
            val callback = PendingIntent.getBroadcast(this, id,
                Intent(this, UpdateReceiver::class.java).setAction(RESULT),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
            val allowed = packageManager.canRequestPackageInstalls()
            check(updatePrefs().edit().putInt("session", id).putInt("target", code)
                .putBoolean("allowed", allowed).putLong("submitted", System.currentTimeMillis())
                .putString("state", InstallState.SUBMITTED.name).commit())
            Log.i(OTA, "submit session=$id automatic=$automatic code=$code canRequest=$allowed")
            session.commit(callback.intentSender)
            submitted = true
        }
    } finally {
        if (!submitted) {
            if (updatePrefs().getInt("session", -1) == id) {
                updatePrefs().edit().putString("state", InstallState.FAILED.name).apply()
            }
            runCatching { installer.abandonSession(id) }
        }
    }
}
