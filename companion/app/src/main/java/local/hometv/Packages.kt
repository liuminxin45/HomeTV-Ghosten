package local.hometv

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.CancellationException
import java.util.zip.ZipFile

internal const val UPDATE_ORIGIN = "http://192.168.0.250:18765"

// The LAN server cannot choose a package, signing identity, or download URL.
enum class Target(val id: String) {
    SELF("local.hometv"),
    PLAYER("com.ghosten.player"),
    LIVING("local.ghosten.living");

    internal val manifest get() = when (this) {
        SELF -> "/latest.json"
        PLAYER -> "/player.json"
        LIVING -> "living.json"
    }
    internal val apk get() = when (this) {
        SELF -> "/HomeTV.apk"
        PLAYER -> "/player.apk"
        LIVING -> "living.apk"
    }
    internal val signer get() = when (this) {
        SELF, LIVING -> "e020eeb79cf150c08885b7f079bd2a7cf0eeb2893bb864a6c1cd11d123ed72b3"
        PLAYER -> "936b3d7d5eec7d463454a240f18c9091cd96b0c3e37134ef7e6194e85e23386c"
    }

    internal fun verifyIdentity(packageName: String, certificate: String?) {
        require(packageName == id && certificate == signer) { "应用包名或签名不匹配" }
    }
}

data class Release(val target: Target, val code: Long, val name: String, val size: Long, val hash: String) {
    init {
        require(code in 1L..Int.MAX_VALUE.toLong())
        require(name.matches(Regex("[0-9A-Za-z.+-]{1,40}")))
        require(size in 1L..268435456L)
        require(hash.matches(Regex("[0-9a-f]{64}")))
    }

    internal fun requireUpgrade(current: Long, explicitLiving: Boolean = false) {
        if (current == 0L && target == Target.LIVING && explicitLiving) return
        require(current in 1L until code) { "仅允许升级已安装的应用" }
    }

    internal fun verifyVersion(actualCode: Long, actualName: String?) {
        require(code == actualCode && name == actualName) { "安装包版本与发布信息不符" }
    }

    internal fun copyVerified(input: InputStream, output: OutputStream, active: () -> Boolean) {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(65536)
        var total = 0L
        while (true) {
            checkActive(active)
            val count = input.read(buffer)
            if (count < 0) break
            total += count
            require(total <= size) { "安装包超出声明的大小" }
            output.write(buffer, 0, count)
            digest.update(buffer, 0, count)
        }
        checkActive(active)
        require(total == size && digest.digest().hex() == hash) { "安装包完整性校验失败" }
    }
}

private fun checkActive(active: () -> Boolean) {
    if (Thread.currentThread().isInterrupted || !active()) throw CancellationException()
}

private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

private fun PackageInfo.verify(target: Target) {
    val cert = signingInfo?.apkContentsSigners?.singleOrNull()
    target.verifyIdentity(packageName, cert?.let {
        MessageDigest.getInstance("SHA-256").digest(it.toByteArray()).hex()
    })
}

private fun JSONObject.integer(key: String): Long {
    val value = get(key)
    require(value is Int || value is Long)
    return (value as Number).toLong()
}

private fun <T> fetch(path: String, sizes: LongRange, read: (InputStream) -> T): T {
    val connection = URL(UPDATE_ORIGIN + path).openConnection(Proxy.NO_PROXY) as HttpURLConnection
    try {
        connection.instanceFollowRedirects = false
        connection.connectTimeout = 5000
        connection.readTimeout = 15000
        connection.useCaches = false
        connection.setRequestProperty("Accept-Encoding", "identity")
        check(connection.responseCode == HttpURLConnection.HTTP_OK) { "更新服务器未返回文件" }
        require(connection.contentLengthLong in sizes) { "更新文件长度异常" }
        return connection.inputStream.use(read)
    } finally {
        connection.disconnect()
    }
}

@Suppress("DEPRECATION")
class Packages(private val context: Context) {
    private val pm get() = context.packageManager
    private val flags = PackageManager.GET_SIGNING_CERTIFICATES

    fun installed(target: Target): Long {
        val info = try {
            pm.getPackageInfo(target.id, flags)
        } catch (_: PackageManager.NameNotFoundException) {
            return 0L
        }
        info.verify(target)
        return info.longVersionCode
    }

    private fun <T> read(target: Target, path: String, sizes: LongRange, block: (InputStream) -> T): T =
        if (target == Target.LIVING) context.assets.open(path).use(block) else fetch(path, sizes, block)

    fun bundled(): Release? {
        val names = context.assets.list("") ?: return null
        if (Target.LIVING.manifest !in names && Target.LIVING.apk !in names) return null
        require(Target.LIVING.manifest in names && Target.LIVING.apk in names)
        return latest(Target.LIVING)
    }

    fun latest(target: Target): Release = read(target, target.manifest, 1L..8192L) { input ->
        val raw = ByteArrayOutputStream()
        val buffer = ByteArray(1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            require(raw.size() + count <= 8192)
            raw.write(buffer, 0, count)
        }
        val json = JSONObject(raw.toString("UTF-8"))
        require(json.get("package") == target.id) { "更新通道不匹配" }
        Release(target, json.integer("versionCode"), json.get("versionName") as String,
            json.integer("size"), json.get("sha256") as String)
    }

    // The installer owns the returned file and deletes it after staging the session.
    fun download(release: Release, explicitLiving: Boolean, active: () -> Boolean): File {
        checkActive(active)
        release.requireUpgrade(installed(release.target), explicitLiving)
        val file = File.createTempFile("update-", ".apk", context.cacheDir)
        try {
            read(release.target, release.target.apk, release.size..release.size) { input ->
                file.outputStream().use { release.copyVerified(input, it, active) }
            }
            checkActive(active)
            val archiveFlags = flags or PackageManager.GET_ACTIVITIES
            val info = requireNotNull(pm.getPackageArchiveInfo(file.absolutePath, archiveFlags)) { "无法读取安装包" }
            info.verify(release.target)
            release.verifyVersion(info.longVersionCode, info.versionName)
            if (release.target == Target.LIVING) {
                require(info.activities?.any {
                    it.name == "com.ghosten.player.LivingActivity" && it.exported && it.enabled
                } == true)
                ZipFile(file).use { zip ->
                    val libs = zip.entries().asSequence().map { it.name }
                        .filter { it.startsWith("lib/") && it.endsWith(".so") }.toSet()
                    require(libs.all { it.startsWith("lib/armeabi-v7a/") } &&
                        "lib/armeabi-v7a/libapp.so" in libs && "lib/armeabi-v7a/libflutter.so" in libs)
                }
            }
            // Another installer might have changed the app while the download ran.
            release.requireUpgrade(installed(release.target), explicitLiving)
            checkActive(active)
            return file
        } catch (failure: Throwable) {
            file.delete()
            throw failure
        }
    }
}
