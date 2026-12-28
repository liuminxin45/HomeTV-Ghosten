package local.hometv.ota

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

// The LAN server cannot override the download host or the installed signing identity.
internal const val BASE = "http://192.168.0.110:18765"
internal data class Release(val code: Int, val name: String, val size: Long, val hash: String)

private suspend fun fetch(path: String, limit: Long, consume: (ByteArray, Int) -> Unit) {
    val connection = URL(BASE + path).openConnection() as HttpURLConnection
    try {
        connection.instanceFollowRedirects = false
        connection.connectTimeout = 5000
        connection.readTimeout = 15000
        connection.useCaches = false
        check(connection.responseCode == HttpURLConnection.HTTP_OK)
        connection.inputStream.use { input ->
            val buffer = ByteArray(65536)
            var total = 0L
            while (true) {
                currentCoroutineContext().ensureActive()
                val n = input.read(buffer)
                if (n < 0) break
                total += n
                check(total <= limit)
                consume(buffer, n)
            }
        }
    } finally {
        connection.disconnect()
    }
}

internal suspend fun Context.latest(): Release {
    val bytes = ByteArrayOutputStream()
    fetch("/latest.json", 8192) { buf, n -> bytes.write(buf, 0, n) }
    val j = JSONObject(bytes.toString("UTF-8"))
    require(j.getString("package") == packageName)
    val code = j.getLong("versionCode")
    require(code in 1..Int.MAX_VALUE.toLong())
    return Release(code.toInt(), j.getString("versionName"), j.getLong("size"), j.getString("sha256")).also {
        require(it.size in 1L..268435456L)
        require(it.name.matches(Regex("[0-9A-Za-z.+-]{1,40}")))
        require(it.hash.matches(Regex("[0-9a-f]{64}")))
    }
}

@Suppress("DEPRECATION")
internal suspend fun Context.download(release: Release): File {
    val dir = File(cacheDir, "updates").apply { mkdirs() }
    val temp = File.createTempFile("pending-", ".apk", dir)
    try {
        val digest = MessageDigest.getInstance("SHA-256")
        temp.outputStream().use { out ->
            fetch("/HomeTV.apk", release.size) { buf, n ->
                out.write(buf, 0, n)
                digest.update(buf, 0, n)
            }
        }
        currentCoroutineContext().ensureActive()
        check(temp.length() == release.size)
        check(digest.digest().joinToString("") { "%02x".format(it) } == release.hash)
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
            else PackageManager.GET_SIGNATURES
        val current = packageManager.getPackageInfo(packageName, flags)
        val apk = requireNotNull(packageManager.getPackageArchiveInfo(temp.absolutePath, flags))
        check(apk.packageName == packageName && apk.versionCode == release.code &&
            apk.versionName == release.name && apk.versionCode > current.versionCode)
        if (Build.VERSION.SDK_INT >= 28) {
            val trusted = requireNotNull(current.signingInfo).apkContentsSigners.toSet()
            check(trusted.isNotEmpty() && trusted == apk.signingInfo?.apkContentsSigners?.toSet())
            check(apk.longVersionCode == release.code.toLong() && apk.longVersionCode > current.longVersionCode)
        } else {
            val trusted = requireNotNull(current.signatures).toSet()
            check(trusted.isNotEmpty() && trusted == apk.signatures?.toSet())
        }
        currentCoroutineContext().ensureActive()
        return File(dir, "HomeTV.apk").also { check(temp.renameTo(it)) }
    } finally {
        temp.delete()
    }
}
