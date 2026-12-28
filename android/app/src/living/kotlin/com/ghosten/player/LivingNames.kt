package com.ghosten.player

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.net.Uri
import android.os.Binder
import android.os.ParcelFileDescriptor
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.json.JSONObject
import java.io.File
import kotlin.concurrent.thread

// No raw file ID, path, member name or title in SQLite, including its journal.
private class Pages(ctx: Context): SQLiteOpenHelper(ctx, "media-index.db", null, 1) {
    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE pages (id TEXT PRIMARY KEY NOT NULL, owner TEXT NOT NULL, slot TEXT NOT NULL, data BLOB NOT NULL)")
        db.execSQL("CREATE INDEX by_owner ON pages(owner)")
        db.execSQL("CREATE INDEX by_slot ON pages(slot)")
    }
    override fun onUpgrade(db: SQLiteDatabase, from: Int, to: Int) = error("Unknown index version")
}

internal class LivingNames(ctx: Context, messenger: BinaryMessenger) {
    private val storage = Pages(ctx)
    private val channel = MethodChannel(messenger, "living/names",
        StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
    init {
        channel.setMethodCallHandler { call, result ->
            try {
                val db = storage.writableDatabase
                val value: Any? = when(call.method) {
                    "pair" -> PairProvider.read(ctx)
                    "list" -> {
                        val owner = call.argument<String>("owner")
                        val slot = call.argument<String>("slot")
                        val tail = call.argument<String>("after") ?: ""
                        val records = mutableMapOf<String,String>()
                        val field = if(owner != null) "owner" else "slot"
                        db.rawQuery("SELECT id,data FROM pages WHERE $field=? AND id>? ORDER BY id LIMIT 32",
                            arrayOf(requireNotNull(owner ?: slot),tail)).use { cursor ->
                            var size = 0
                            while(cursor.moveToNext()) {
                                val id = cursor.getString(0)
                                val bytes = LivingCrypto.decrypt("name:$id",cursor.getBlob(1))
                                records[id] = bytes.toString(Charsets.UTF_8)
                                size += bytes.size
                                if(size >= 512*1024) break
                            }
                        }
                        records
                    }
                    "forget" -> db.delete("pages","slot=?",arrayOf(requireNotNull(call.arguments as? String)))
                    "commit" -> {
                        val rows = requireNotNull(call.argument<List<List<String>>>("rows"))
                        val drop = requireNotNull(call.argument<List<String>>("drop"))
                        db.beginTransaction()
                        try {
                            for (id in drop) db.delete("pages","id=?",arrayOf(id))
                            for (row in rows) {
                                val data = row[3].toByteArray()
                                require(data.size < 1024*1024)
                                db.execSQL("INSERT OR REPLACE INTO pages VALUES (?,?,?,?)",
                                    arrayOf(row[0],row[1],row[2],LivingCrypto.encrypt("name:" + row[0],data)))
                            }
                            db.setTransactionSuccessful()
                        } finally { db.endTransaction() }
                        null
                    }
                    else -> error("Unknown operation")
                }
                result.success(value)
            } catch (_: Exception) {
                result.error("names","Local media index unavailable",null)
            }
        }
    }
    fun close() {
        channel.setMethodCallHandler(null)
        storage.close()
    }
}

// Android's shell content client transports an enrollment over stdin. No secrets
// appear in shell arguments, logs, public storage, intents or readback.
class PairProvider : ContentProvider() {
    companion object {
        private const val KEY = "agent.enrollment.v1"
        private fun file(ctx: Context) = AtomicFile(File(ctx.noBackupFilesDir,"agent.pair"))
        @Synchronized fun read(ctx: Context): String? {
            val store = file(ctx)
            if(!store.baseFile.exists()) return null
            return LivingCrypto.decrypt(KEY,store.readFully()).toString(Charsets.UTF_8)
        }
        @Synchronized private fun set(ctx: Context, data: ByteArray?) {
            val store = file(ctx)
            if (data == null) { store.delete(); return }
            val encrypted = LivingCrypto.encrypt(KEY,data)
            val stream = store.startWrite()
            try {
                stream.write(encrypted)
                store.finishWrite(stream)
            } catch (e: Exception) { store.failWrite(stream); throw e }
        }
    }
    private fun checkShell(uri: Uri) {
        if(Binder.getCallingUid() != 2000 || uri.path != "/agent") throw SecurityException()
    }
    override fun onCreate() = true
    override fun getType(uri: Uri): String? = null
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, args: Array<out String>?, sort: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun update(uri: Uri, values: ContentValues?, where: String?, args: Array<out String>?) = 0
    override fun delete(uri: Uri, where: String?, args: Array<out String>?): Int {
        checkShell(uri)
        set(requireNotNull(context),null)
        return 1
    }
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        checkShell(uri)
        val ctx = requireNotNull(context)
        val write = mode.startsWith("w")
        require(write || mode == "r")
        val (reader, writer) = ParcelFileDescriptor.createPipe()
        thread(name="living-pair") {
            runCatching {
                if (write) {
                    ParcelFileDescriptor.AutoCloseInputStream(reader).use { source ->
                        val buffer = ByteArray(32769)
                        var size = 0
                        while(size < buffer.size) {
                            val n = source.read(buffer,size,buffer.size-size)
                            if(n <= 0) break
                            size += n
                        }
                        require(size in 1..32768)
                        val data = buffer.copyOf(size)
                        val obj = JSONObject(data.toString(Charsets.UTF_8))
                        require(obj.getInt("v")==1 && obj.getInt("port") in 1024..65535)
                        require(obj.getString("grantRef").matches(Regex("g_[a-f0-9]{32}")))
                        for (attr in listOf("host","serverName","caPem","certPem","keyPem")) require(obj.getString(attr).isNotBlank())
                        set(ctx,data)
                    }
                } else {
                    ParcelFileDescriptor.AutoCloseOutputStream(writer).use { out ->
                        val raw = read(ctx)
                        val obj = JSONObject().put("paired",raw != null)
                        if(raw != null) obj.put("grantRef",JSONObject(raw).getString("grantRef"))
                        out.write(obj.toString().toByteArray())
                    }
                }
            }
        }
        return if(write) writer else reader
    }
}
