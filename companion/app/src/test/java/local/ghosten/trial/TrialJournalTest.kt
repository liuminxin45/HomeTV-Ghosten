package local.ghosten.trial

import java.io.File
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class TrialJournalTest {
    @get:Rule val folder = TemporaryFolder()
    private val now = 21000 * DAY + 1500
    private fun fields(ts: Long = now) = mapOf<String,Any>(
        "ts" to ts, "module" to "app", "event" to "resume", "status" to "ok",
        "trace" to "0123456789abcdef", "ms" to 11, "metrics" to mapOf("count" to 4)
    )
    private fun row(ts: Long = now) = TrialRow.parse(fields(ts),ts)!!
    private val run = "0123456789abcdef"

    @Test fun canonicalLineAndMetricSnapshot() {
        val metrics = mutableMapOf("count" to 4)
        val snapshot = TrialRow.parse(fields()+("metrics" to metrics),now)!!
        metrics["path"] = 1
        val expected = """{"v":1,"ts":$now,"source":"tv","build":57,"run":"$run","seq":1,"module":"app","event":"resume","status":"ok","ms":11,"trace":"$run","metrics":{"count":4}}"""
        assertEquals(expected + "\n", snapshot.line("tv",57,run,1))
    }

    @Test fun schemaFailsClosed() {
        listOf(
            "module" to "update", "event" to "resume\n", "status" to "secret",
            "url" to "https://example.org", "trace" to "0123456789abcdefg", "ms" to -1,
            "ms" to 604800001L, "ts" to now+60001, "ts" to now-DAY-1,
            "metrics" to mapOf("file" to 13), "metrics" to mapOf("count" to 1e13),
            "metrics" to mapOf("count" to Double.NaN), "metrics" to mapOf("count" to true),
            "metrics" to mapOf("fps" to "60"), "metrics" to mapOf("fps" to Double.POSITIVE_INFINITY),
            "metrics" to TrialSchema.metrics.take(25).associateWith { 1 }
        ).forEach { value -> assertNull(value.first, TrialRow.parse(fields() + value,now)) }
    }

    @Test fun overflowAndBadPayloadReportExactlyOneCount() {
        val queue = TrialQueue(2)
        assertTrue(queue.offer(fields(),now))
        assertTrue(queue.offer(fields(),now))
        assertFalse(queue.offer(fields(),now))
        assertFalse(queue.offer(mapOf("ts" to now,"account" to "invalid"),now))
        assertTrue(queue.pending)
        val batch = queue.drain(now)
        assertEquals(3,batch.size)
        assertEquals("dropped",batch.first().event)
        assertEquals(2L,batch.first().metrics["count"])
        assertFalse(queue.pending)
        assertTrue(queue.drain(now).isEmpty())
    }

    @Test fun privateReaderOnlyAcceptsOneUriAndNoWriteModes() {
        assertFalse(allowedReader(10123,10450,true))
        assertFalse(allowedReader(2000,10450,false))
        assertTrue(allowedReader(2000,10450,true))
        assertTrue(allowedReader(10450,10450,false))
        val path = "content://local.hometv.trial/events"
        assertTrue(allowedPath("local.hometv",path,"r"))
        for (mode in listOf("w","rw","rwt","wa")) assertFalse(allowedPath("local.hometv",path,mode))
        for (suffix in listOf("?file=all","/","/../name","%2f","#events")) {
            assertFalse(allowedPath("local.hometv",path+suffix,"r"))
        }
        assertFalse(allowedPath("local.ghosten.living",path,"r"))
    }

    @Test fun rollsOnDayAndPrunesEvenWithoutNewRecords() {
        val dir = folder.newFolder()
        val store = TrialJournal(dir,"tv",57)
        val untouched = File(dir,"unrelated.ndjson").also { it.writeText("safe") }
        for (i in 0..11) store.append(now+i*DAY,listOf(row(now+i*DAY)))
        assertEquals(7,dir.listFiles()!!.count { it.name.startsWith("trial-") })
        store.prune(now+18*DAY)
        assertEquals(listOf(untouched),dir.listFiles()!!.toList())
    }

    @Test fun snapshotHidesIncompleteTailAndRejectsMatchingDirectoryNames() {
        val dir = folder.newFolder()
        val store = TrialJournal(dir,"tv",57)
        store.append(now,listOf(row()))
        val file = dir.listFiles()!!.single()
        val size = file.length()
        file.appendText("{\\\"ts\\\":")
        val other = File(dir,"trial-1-1.ndjson").also { it.mkdir() }
        val snapshot = store.snapshot(now+DAY)
        val (input, length) = snapshot.single()
        input.use { assertEquals(size,length) }
        assertTrue(other.isDirectory)
    }

    @Test fun partialWriteRepairRestartCapacityAndOrderedRead() {
        val dir = folder.newFolder()
        val store = TrialJournal(dir,"updater",20466,500,3)
        store.append(now,List(40){ row() })
        val files = dir.listFiles()!!
        assertEquals(3,files.size)
        assertTrue(files.all { it.length() <= 500 })
        val snapshot = store.snapshot(now)
        val rows = snapshot.flatMap { (stream,length) ->
            stream.use {
                val raw = it.readBytes()
                assertEquals(length,raw.size.toLong())
                raw.decodeToString().lines().filter { it.isNotEmpty() }
            }
        }
        assertTrue(rows.last().contains("\"seq\":40,"))
        val tail = files.maxBy { it.name.substringAfterLast('-').substringBefore('.').toInt() }
        tail.appendText("{\"v\":")
        TrialJournal(dir,"updater",20466,500,3).append(now,listOf(row()))
        val all = dir.listFiles()!!.flatMap { it.readLines() }
        assertTrue(all.any { it.contains("\"seq\":1,") })
        assertTrue(all.all { it.startsWith("{\"v\":1,") && it.endsWith("}") })
        assertTrue(dir.listFiles()!!.sumOf { it.length() }<=1500)
    }
}
