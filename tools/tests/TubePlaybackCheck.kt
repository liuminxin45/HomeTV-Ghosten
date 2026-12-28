package com.ghosten.player

// Host JVM. No WebView, network or Android dependencies.
fun main() {
    fun end(state:Int=0, verified:Boolean=true, p:Int=19, d:Int=19,
            index:Int=0, size:Int=2, cursor:Int=index, choosing:Boolean=false,
            controls:Boolean=false, more:Boolean=false) =
        TubePlayback.end(state,verified,p,d,index,size,cursor,choosing,controls,more)
    val no = TubePlayback.End.IGNORE
    for (state in listOf(-1,1,2,3,5)) check(end(state=state)==no)
    check(end(verified=false)==no)
    check(end(p=0)==no)
    check(end(p=3)==no)
    check(end(d=0)==no)
    check(end(index=-1)==no)
    check(end(size=0)==no)
    check(end(choosing=true)==TubePlayback.End.WAIT)
    check(end(controls=true)==TubePlayback.End.WAIT)
    check(end(cursor=1)==TubePlayback.End.WAIT)
    check(end(p=18)==TubePlayback.End.NEXT)
    check(end(index=1)==TubePlayback.End.DONE)
    check(end(index=1,more=true)==TubePlayback.End.PAGE)
    for(code in listOf(100,101,150)) {
        check(TubePlayback.skipRestricted(code,true,2,0,2))
        check(!TubePlayback.skipRestricted(code,false,0,0,2))
        check(!TubePlayback.skipRestricted(code,true,3,0,2))
        check(!TubePlayback.skipRestricted(code,true,0,1,2))
    }
    for(code in listOf(-5,-3,2,5,153)) check(!TubePlayback.skipRestricted(code,true,0,0,2))
    println("PASS native player end, menu, cursor, continuation and error cases")
}
