package com.ghosten.player

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import java.io.FileNotFoundException

/** One use, same live session, no files or window capture. Public test film only. */
class ExploreProof: ContentProvider() {
    companion object {
        private var frame: Triple<String,Long,ByteArray>? = null
        @Synchronized fun clear(){ frame=null }
        @Synchronized fun save(token:String, bytes:ByteArray){
            frame=Triple(token,SystemClock.elapsedRealtime()+6000,bytes)
        }
        @Synchronized private fun take(token:String):ByteArray?{
            val data=frame ?: return null
            if(data.first!=token || data.second<SystemClock.elapsedRealtime())return null
            frame=null
            return data.third
        }
    }
    override fun onCreate()=true
    override fun getType(uri:Uri)="image/png"
    override fun openFile(uri:Uri,mode:String):ParcelFileDescriptor{
        if (Binder.getCallingUid()!=2000 || mode!="r" || uri.query!=null || uri.fragment!=null ||
            uri.pathSegments.size!=1 || !uri.pathSegments[0].matches(Regex("[0-9a-f]{32}"))) throw FileNotFoundException()
        val data=take(uri.pathSegments[0])?:throw FileNotFoundException()
        return openPipeHelper(uri,"image/png",null,data) { fd,_,_,_,png ->
            try { ParcelFileDescriptor.AutoCloseOutputStream(fd).use { it.write(png) } } catch(_:java.io.IOException) {}
        }
    }
    override fun query(uri:Uri,projection:Array<out String>?,selection:String?,selectionArgs:Array<out String>?,sortOrder:String?):Cursor?=null
    override fun insert(uri:Uri,values:ContentValues?):Uri?=null
    override fun delete(uri:Uri,selection:String?,selectionArgs:Array<out String>?)=0
    override fun update(uri:Uri,values:ContentValues?,selection:String?,selectionArgs:Array<out String>?)=0
}
