package local.ghosten.trial

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.ParcelFileDescriptor
import android.os.Process
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** No disk access, network, logcat or unbounded work from a producer. */
object TrialLog {
    private val queue = TrialQueue()
    private val writer = Executors.newSingleThreadScheduledExecutor { job ->
        Thread(job,"ghosten-trial").apply { isDaemon = true }
    }
    private val started = AtomicBoolean()
    private val scheduled = AtomicBoolean()
    private val began = AtomicBoolean()
    private var journal: TrialJournal? = null
    private lateinit var app: Context

    @Suppress("DEPRECATION")
    private fun getJournal(): TrialJournal {
        journal?.let { return it }
        val source = when(app.packageName) {
            "local.ghosten.living" -> "tv"
            "local.hometv" -> "updater"
            else -> throw IllegalStateException()
        }
        val code = app.packageManager.getPackageInfo(app.packageName,0).versionCode.toLong()
        val root = File(app.noBackupFilesDir.canonicalFile, "trial-v1")
        return TrialJournal(root, source, code).also { journal = it }
    }

    // ContentProvider initialization runs before activity, receiver or idle jobs.
    internal fun start(context: Context) {
        if (!started.compareAndSet(false,true)) return
        app = context.applicationContext ?: context
        writer.scheduleWithFixedDelay({
            runCatching { getJournal().prune(System.currentTimeMillis()) }
            flush()
        }, 0, 15, TimeUnit.MINUTES)
    }

    private fun flush() {
        val now = System.currentTimeMillis()
        val entries = queue.drain(now)
        if (entries.isEmpty()) return
        try {
            getJournal().append(now, entries)
        } catch (_: Exception) {
            queue.lose(entries.size)
        }
    }

    private fun requestFlush() {
        if (scheduled.compareAndSet(false,true)) {
            writer.schedule({
                scheduled.set(false)
                flush()
            }, 350, TimeUnit.MILLISECONDS)
        }
    }

    fun batch(data: Any?): Int {
        val items = data as? List<*> ?: return 0
        val now = System.currentTimeMillis()
        queue.lose(items.size - 128)
        var count = 0
        for (i in 0 until minOf(128, items.size)) {
            if (queue.offer(items[i] as? Map<*, *>, now)) count++
        }
        if (queue.pending) requestFlush()
        return count
    }

    fun event(module: String, event: String, status: String = "ok",
              ms: Long? = null, metrics: Map<String,Number> = emptyMap(), trace: String? = null) {
        val now = System.currentTimeMillis()
        if (began.compareAndSet(false,true)) queue.offer(mapOf(
            "ts" to now, "module" to "app", "event" to "process", "status" to "start"
        ),now)
        val row = mutableMapOf<String,Any>(
            "ts" to now, "module" to module, "event" to event, "status" to status
        )
        if (ms != null) row["ms"] = ms
        if (trace != null) row["trace"] = trace
        if (metrics.isNotEmpty()) row["metrics"] = metrics
        queue.offer(row,now)
        requestFlush()
    }

    internal fun export(pipe: ParcelFileDescriptor) {
        // This method runs on the pipe worker. A slow or closed ADB reader
        // cannot block the journal, even while files rotate.
        val files = writer.submit(java.util.concurrent.Callable {
            flush()
            getJournal().snapshot(System.currentTimeMillis())
        }).get()
        try {
            val out = java.io.FileOutputStream(pipe.fileDescriptor).buffered()
            val buffer = ByteArray(16 * 1024)
            for ((stream,size) in files) {
                var remaining = size
                while(remaining > 0) {
                    val taken = stream.read(buffer,0,minOf(remaining,buffer.size.toLong()).toInt())
                    if (taken < 0) break
                    out.write(buffer,0,taken)
                    remaining -= taken
                }
            }
            out.flush()
        } finally {
            files.forEach { runCatching { it.first.close() } }
        }
    }
}

/** Only the DUMP-authorized OS shell, system or same app can read the
 * single fixed endpoint. There are no filenames, SQL or URI grants. */
class TrialProvider : ContentProvider() {
    private val reading = AtomicBoolean()

    override fun onCreate(): Boolean {
        val ctx = context ?: return false
        TrialLog.start(ctx)
        return true
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val app = context ?: throw FileNotFoundException()
        val uid = Binder.getCallingUid()
        val granted = app.checkCallingOrSelfPermission("android.permission.DUMP") == PackageManager.PERMISSION_GRANTED
        if (!allowedReader(uid, Process.myUid(), granted)) throw SecurityException()
        if (!allowedPath(app.packageName,uri.toString(),mode) || !reading.compareAndSet(false,true)) {
            throw FileNotFoundException()
        }
        try {
            return openPipeHelper(uri, "application/x-ndjson", null, Unit) { pipe, _, _, _, _ ->
                try { TrialLog.export(pipe) }
                catch (_: Exception) { /* Client disconnected or private storage unavailable. */ }
                finally { reading.set(false) }
            }
        } catch (e: Exception) {
            reading.set(false)
            throw e
        }
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                       selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
}

internal fun allowedReader(uid: Int, own: Int, dump: Boolean): Boolean =
    uid == own || ((uid == 2000 || uid == 1000) && dump)
internal fun allowedPath(app: String, uri: String, mode: String): Boolean =
    mode == "r" && uri == "content://$app.trial/events"
