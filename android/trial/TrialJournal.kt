package local.ghosten.trial

import java.io.File
import java.io.FileInputStream
import java.io.RandomAccessFile
import java.security.SecureRandom
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.atomic.AtomicLong

internal const val DAY = 86_400_000L
private val token = Regex("^[0-9a-f]{16}$")
private val fields = setOf("ts", "module", "event", "status", "ms", "metrics", "trace")

/** Only predeclared labels and finite counters enter the queue. No raw payloads. */
internal class TrialRow private constructor(
    val ts: Long, val module: String, val event: String, val status: String,
    val ms: Long?, val metrics: Map<String, Number>, val trace: String?
) {
    companion object {
        fun parse(data: Map<*, *>, now: Long): TrialRow? {
            if (data.size > fields.size || !data.keys.all { it in fields }) return null
            val ts = integer(data["ts"]) ?: return null
            if (ts < now - DAY || ts > now + 60_000) return null
            val module = data["module"] as? String ?: return null
            val event = data["event"] as? String ?: return null
            val status = data["status"] as? String ?: return null
            if (status !in TrialSchema.statuses || !TrialSchema.allows(module, event)) return null
            val ms = integer(data["ms"])
            if (data.containsKey("ms") && (ms == null || ms !in 0..7 * DAY)) return null
            val trace = data["trace"] as? String
            if (data.containsKey("trace") && (trace == null || !token.matches(trace))) return null
            val values = data["metrics"] as? Map<*, *>
            if (data.containsKey("metrics") && (values == null || values.size > 24)) return null
            val safe = mutableMapOf<String, Number>()
            if (values != null) for ((key, value) in values) {
                if (key !is String || key !in TrialSchema.metrics) return null
                if (value !is Int && value !is Long && value !is Double) return null
                val number = value as Number
                val d = number.toDouble()
                if (!d.isFinite() || d < 0 || d > 1e12) return null
                safe[key] = number
            }
            return TrialRow(ts, module, event, status, ms, safe, trace)
        }

        private fun integer(value: Any?) = when(value) {
            is Long -> value
            is Int -> value.toLong()
            else -> null
        }
    }

    // Strings are all finite schema enums or 16 hex digits. No free text or
    // dynamic metric keys are interpolated, even if the sender is compromised.
    fun line(source: String, build: Long, run: String, seq: Long): String {
        require(source == "tv" || source == "updater")
        require(build in 1..Int.MAX_VALUE.toLong() && token.matches(run) && seq > 0)
        return buildString(280) {
            append("""{"v":1,"ts":$ts,"source":"$source","build":$build,"run":"$run","seq":$seq""")
            append(""","module":"$module","event":"$event","status":"$status"""")
            if (ms != null) append(""","ms":$ms""")
            if (trace != null) append(""","trace":"$trace"""")
            if (metrics.isNotEmpty()) {
                append(""","metrics":{""")
                var comma = false
                for ((key, value) in metrics) {
                    if (comma) append(',')
                    append(""""$key":$value""")
                    comma = true
                }
                append('}')
            }
            append("}\n")
        }
    }
}

internal class TrialQueue(capacity: Int = 512) {
    private val rows = ArrayBlockingQueue<TrialRow>(capacity)
    private val dropped = AtomicLong()
    val pending get() = rows.isNotEmpty() || dropped.get() > 0
    fun lose(count: Int) { if (count > 0) dropped.addAndGet(count.toLong()) }
    fun offer(data: Map<*, *>?, now: Long): Boolean {
        val row = data?.let { TrialRow.parse(it, now) }
        if (row != null && rows.offer(row)) return true
        lose(1)
        return false
    }
    fun drain(now: Long): List<TrialRow> {
        val out = ArrayList<TrialRow>()
        val loss = dropped.getAndSet(0)
        if (loss > 0) TrialRow.parse(mapOf(
            "ts" to now, "module" to "log", "event" to "dropped", "status" to "warn",
            "metrics" to mapOf("count" to loss.coerceAtMost(1_000_000_000_000L))
        ), now)?.let(out::add)
        rows.drainTo(out)
        return out
    }
}

/** Single writer. Snapshots pin open file handles, not the app's writer. */
internal class TrialJournal(
    private val dir: File, private val source: String, private val build: Long,
    private val bytes: Long = 1_048_576, private val limit: Int = 8
) {
    private val run = SecureRandom().nextLong().toULong().toString(16).padStart(16, '0')
    private var seq = 0L
    private val name = Regex("""trial-(\d{1,8})-(\d{1,9})\.ndjson""")
    private data class Volume(val file: File, val day: Long, val index: Int)

    private fun volumes(now: Long): MutableList<Volume> {
        if (!dir.isDirectory) check(dir.mkdirs())
        check(dir.canonicalFile == dir.absoluteFile)
        val day = now / DAY
        val files = checkNotNull(dir.listFiles()).mapNotNull { file ->
            val groups = name.matchEntire(file.name)?.groupValues ?: return@mapNotNull null
            if (!file.isFile || file.canonicalFile != file.absoluteFile) return@mapNotNull null
            val v = Volume(file, groups[1].toLong(), groups[2].toInt())
            if (v.day !in day - 6..day || file.length() > bytes) {
                check(file.delete())
                null
            } else v
        }.sortedWith(compareBy<Volume>{it.day}.thenBy{it.index}).toMutableList()
        while (files.size > limit) check(files.removeAt(0).file.delete())
        return files
    }

    fun prune(now: Long) { volumes(now) }

    // A killed process can leave an incomplete final record. Use a
    // bounded tail scan before both appending and exporting old segments.
    private fun completeLength(file: RandomAccessFile): Long {
        val size = file.length()
        if (size == 0L) return 0
        file.seek(size - 1)
        if (file.read() == 10) return size
        val tail = ByteArray(minOf(size,4096L).toInt())
        file.seek(size - tail.size)
        file.readFully(tail)
        val index = tail.indexOfLast { it.toInt() == 10 }
        return if (index < 0) 0 else size - tail.size + index + 1
    }

    fun append(now: Long, rows: List<TrialRow>) {
        if (rows.isEmpty()) return
        val files = volumes(now)
        val day = now / DAY
        var current = files.lastOrNull()?.takeIf { it.day == day }
        var position = current?.file?.length() ?: 0L
        if (position > 0) RandomAccessFile(current!!.file, "rw").use { file ->
            val complete = completeLength(file)
            if (position != complete) file.setLength(complete)
            position = complete
        }
        var output: java.io.OutputStream? = null
        try {
            for (row in rows) {
                val raw = row.line(source, build, run, ++seq).toByteArray()
                require(raw.size <= minOf(bytes,4096L))
                if (current == null || position + raw.size > bytes) {
                    output?.close()
                    output = null
                    val index = (current?.index ?: -1) + 1
                    while (files.size >= limit) check(files.removeAt(0).file.delete())
                    val file = File(dir,"trial-$day-$index.ndjson")
                    check(file.createNewFile())
                    current = Volume(file,day,index)
                    files.add(current)
                    position = 0
                }
                if (output == null) output = java.io.FileOutputStream(current.file, true).buffered()
                output.write(raw)
                position += raw.size
            }
        } finally {
            output?.close()
        }
    }

    fun snapshot(now: Long): List<Pair<FileInputStream, Long>> {
        val opened = mutableListOf<Pair<FileInputStream,Long>>()
        try {
            for (v in volumes(now)) {
                val size = RandomAccessFile(v.file,"r").use(::completeLength)
                if (size > 0) opened.add(FileInputStream(v.file) to size)
            }
            return opened
        } catch (e: Exception) {
            opened.forEach { runCatching { it.first.close() } }
            throw e
        }
    }
}
