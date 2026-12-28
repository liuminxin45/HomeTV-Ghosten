package com.ghosten.player

/** Host JVM check of exactly the window sizing and visibility rules used by the TV. */
fun main() {
    val page = PhoneFrame()
    val stale = checkNotNull(page.begin(0))
    check(page.begin(1000) == null)
    page.reset()
    val beforeCommit = checkNotNull(page.begin(2000))
    page.commit()
    val first = checkNotNull(page.begin(26000))
    check(!page.accept(stale) && !page.accept(beforeCommit) && page.pending)
    check(page.accept(first) && !page.accept(first) && page.replies == 1)
    check(!page.expired(26000, false) && page.expired(90000, false))
    page.reset()
    check(!page.current(first) && page.expired(25000, false) && !page.expired(25000, true))
    val input = MusicPhoneControls()
    check(!input.point(Float.NaN, 0.5f) && !input.point(0.5f, 1f))
    check(input.point(0.45f, 0.67f))
    repeat(120) { input.move(-1, 0, it); input.move(0, 1, it) }
    check(input.x > 0 && input.x < 0.01 && input.y < 1 && input.y > 0.99f)
    val old = input.x to input.y
    input.toggle()
    val reached = mutableSetOf<Int>()
    repeat(4) {
        repeat(3) { reached.add(input.index); input.move(-1, 0, it) }
        input.move(0, -1, 0)
    }
    check(reached == (0..11).toSet() && input.index == 4)
    input.toggle()
    check(!input.pad && input.x to input.y == old)
    val pad = MusicPhoneControls()
    pad.slide(20, -30)
    check(kotlin.math.abs(pad.x - .52f) < 1e-5f && kotlin.math.abs(pad.y - .47f) < 1e-5f)
    pad.toggle()
    val padCells = mutableSetOf<Int>()
    pad.slide(-200,-100)
    for (row in 0..3) {
        repeat(3) { padCells.add(pad.index); pad.slide(160, 0) }
        pad.slide(-160,95)
        pad.slide(-160,0)
    }
    check(padCells == (0..11).toSet())
    pad.toggle()
    repeat(10) { pad.slide(-250,250) }
    check(pad.x > 0f && pad.x < .01f && pad.y < 1f && pad.y > .99f)
    val observed = intArrayOf(320, 227, 540, 394)
    for (density in listOf(1f, 1.25f, 1.5f, 2f, 2.625f, 3f)) {
        val viewport = MusicLoginLayout(density)
        check(kotlin.math.abs(viewport.width / density - 1180f) < 1f)
        check(kotlin.math.abs(viewport.height / density - 760f) < 1f)
        val box = checkNotNull(viewport.toPixels(observed))
        check(box[0] + box[2] <= viewport.width && box[1] + box[3] <= viewport.height)
        val edge = checkNotNull(viewport.toPixels(intArrayOf(820,520,360,240)))
        check(edge[0]+edge[2] == viewport.width && edge[1]+edge[3] == viewport.height)
    }
    val tv = MusicLoginLayout(2f)
    check(tv.width == 2360 && tv.height == 1520)
    check(tv.toPixels(observed)!!.contentEquals(intArrayOf(640,454,1080,788)))
    for (bad in listOf(
        intArrayOf(-1, 0, 540, 394), intArrayOf(0, 0, 100, 100),
        intArrayOf(500, 410, 540, 394), intArrayOf(1,2,3),
        intArrayOf(Int.MAX_VALUE, 0, 540, 394), intArrayOf(0,0,Int.MAX_VALUE,394)
    )) check(tv.toPixels(bad) == null)

    val ordinary = MusicFormProgress()
    check(ordinary.state == "connecting" && !ordinary.shown)
    ordinary.committed()
    check(ordinary.state == "rendering" && !ordinary.shown)
    ordinary.located()
    check(ordinary.measured && ordinary.state == "ready" && !ordinary.original)
    val original = MusicFormProgress()
    repeat(3) { original.checked() }
    original.formRequested()
    check(original.state == "preparing" && !original.shown)
    original.checked()
    original.committed()
    check(!original.shown)
    original.checked()
    check(original.shown && !original.measured && original.state == "original")
    original.located()
    check(original.measured && !original.original && original.state == "ready")
    val late = MusicFormProgress()
    late.formRequested()
    repeat(2) { late.checked() }
    check(!late.shown)
    late.committed()
    check(late.original)
    check(!MusicFormProgress().shown)
    val form = MusicFormProgress()
    val stalled = MusicPageLoad()
    check(stalled.stage(form) == "connecting")
    stalled.request()
    stalled.browser(17_999, 10)
    check(stalled.stage(form) == "document")
    check(stalled.remaining(18_000) == 0L && stalled.failure == "connect_timeout")

    // Slow browser run. The page requested its first key after the previous
    // 18 s cutoff and rendered the form before the load event at ~33 s.
    val slow = MusicPageLoad()
    slow.request()
    slow.asset(262, false)
    check(slow.stage(form) == "assets" && slow.failure == "page_timeout")
    slow.asset(500, true)
    check(slow.stage(form) == "scripts" && slow.failure == "script_timeout")
    slow.loginFrame(681)
    check(slow.stage(form) == "login_frame")
    check(slow.remaining(18_203) > 0)
    slow.challenge(18_203)
    form.formRequested()
    check(slow.stage(form) == "preparing" && slow.failure == "form_timeout")
    check(slow.remaining(33_211) > 0)
    form.located()
    check(slow.stage(form) == "ready")
    val latePage = MusicPageLoad()
    latePage.commit(17_000)
    check(latePage.remaining(18_000) == 25_000L)
    latePage.commit(42_999)
    check(latePage.remaining(43_000) == 0L)
    val lateKey = MusicPageLoad()
    lateKey.challenge(17_900)
    lateKey.challenge(32_000)
    check(lateKey.remaining(47_900) == 0L)
    val blocked = MusicPageLoad()
    blocked.challenge(9000)
    repeat(50) { blocked.poll(10_000L + 2_000L * it) }
    check(blocked.remaining(39_000) == 0L)
    val busy = MusicPageLoad()
    repeat(120) {
        busy.browser(it * 1000L, it)
        busy.asset(it * 1000L, true)
        busy.loginFrame(it * 1000L)
    }
    check(busy.remaining(MusicPageLoad.MAX_WAIT_MS) == 0L)
    check(MusicPageLoad().remaining(18_000) == 0L)
    // Replay Chromium 119's slow script trace. Build 96 stopped at 39,913 ms.
    fun frameWithScripts() = MusicPageLoad().apply {
        request()
        asset(354, true)
        loginFrame(685)
        repeat(7) { asset(3611, true) }
        repeat(8) { asset(3913, true) }
    }
    val renderer = frameWithScripts()
    check(renderer.remaining(39_913) == 0L)
    renderer.beginProbe(4_430)
    check(renderer.remaining(39_913) == 33_483L)
    check(renderer.remaining(40_050) > 0)
    renderer.endProbe(40_128, 1)
    check(renderer.remaining(41_804) > 0)
    repeat(8) { renderer.asset(41_804, true) }
    renderer.challenge(41_805)
    renderer.beginProbe(42_064)
    renderer.endProbe(48_269, 2)
    check(renderer.remaining(49_180) > 0)
    val sample = renderer.snapshot(49_180)
    check(sample["probe_ms"] == 35_698L && sample["ready"] == 2)
    check(sample["count"] == 2 && sample["attempts"] == 24)
    check(sample["partial"] == 0 && sample["scene"] == 18)
    check(sample["stall_ms"] == 37_903L)
    check(renderer.remaining(82_009) == 0L)

    // ThunderBird build 97, 2026-12-26 16:20. No /login request yet.
    // One probe completed. The second was still pending at the old cutoff.
    fun desktopShell() = MusicPageLoad().apply {
        request()
        beginProbe(300)
        endProbe(320, 0)
        asset(614, true)
        asset(700, true)
        beginProbe(1040)
    }
    val shell = desktopShell()
    val early = shell.snapshot(36_614)
    check(early["count"] == 1 && early["attempts"] == 2 && early["ready"] == 0)
    check(early["partial"] == 1 && early["probe_ms"] == 35_574L)
    check(early["stall_ms"] == 33_574L && shell.remaining(36_614) == 33_574L)
    // Simulated continuation through a second long task inside the login frame.
    shell.endProbe(46_500, 0)
    shell.loginFrame(46_510)
    shell.beginProbe(46_600)
    check(shell.remaining(86_000) > 0)
    shell.endProbe(87_000, 2)
    shell.startScan(88_000)
    shell.challenge(88_000)
    check(shell.remaining(91_000) > 0 && shell.remaining(120_910) == 0L)
    check(shell.remaining(120_909) == 1L)
    val returned = desktopShell().apply { endProbe(1240, 0) }
    check(returned.remaining(36_614) == 0L)
    check(desktopShell().apply { cancelProbe() }.remaining(36_614) == 0L)
    check(desktopShell().apply { resourceFailure(6, 503) }.remaining(36_614) == 0L)
    check(desktopShell().remaining(120_000) > 0L)
    check(desktopShell().remaining(300_000) == 0L)
    val cssOnly = MusicPageLoad().apply { request(); asset(614, false); beginProbe(1040) }
    check(cssOnly.remaining(26_614) == 0L)
    val afterExpiry = returned.apply { beginProbe(36_614) }
    check(afterExpiry.remaining(50_000) == 0L)

    // Reproduce build 98. Five geometry calls completed. The official
    // login iframe is loading but another probe has waited 116,114 ms.
    fun slowFrame() = frameWithScripts().apply {
        commit(1000)
        repeat(5) {
            beginProbe(1100L + 500 * it)
            endProbe(1120L + 500 * it, 1)
        }
        beginProbe(3887)
    }
    val prep = slowFrame()
    check(prep.snapshot(120_001)["probe_ms"] == 116_114L)
    check(prep.remaining(120_001) > 0 && prep.scanLeft(120_001) == null)
    prep.endProbe(195_000, 2)
    check(prep.startScan(196_000))
    prep.challenge(196_000)
    check(!prep.startScan(225_000))
    check(prep.scanLeft(225_000) == 121_000L)
    check(prep.scanLeft(346_000) == 0L)
    val atLimit = slowFrame()
    check(atLimit.remaining(299_999) > 0 && atLimit.remaining(300_000) == 0L)
    atLimit.startScan(299_999)
    atLimit.challenge(299_999)
    check(atLimit.remaining(300_000) > 0 && atLimit.remaining(329_999) == 0L)
    check(MusicPageLoad.VISIT_LIMIT_MS == 460_000L)

    val interactive = frameWithScripts()
    repeat(50) {
        interactive.beginProbe(4000L + 700 * it)
        interactive.endProbe(4030L + 700 * it, 3)
    }
    check(interactive.remaining(39_913) == 0L)
    val frozen = frameWithScripts()
    frozen.beginProbe(4_430)
    check(frozen.remaining(119_999) == 1L && frozen.remaining(120_000) == 0L)
    check(frozen.snapshot(65_000)["partial"] == 1)
    val navigation = frameWithScripts()
    navigation.beginProbe(4_430)
    navigation.cancelProbe()
    navigation.endProbe(39_850, 2)
    check(navigation.remaining(39_913) == 0L && navigation.snapshot(40_000)["count"] == 0)
    val noResources = MusicPageLoad()
    noResources.request()
    noResources.beginProbe(1000)
    check(noResources.remaining(18_000) == 0L)
    val denied = frameWithScripts()
    denied.beginProbe(5000)
    denied.resourceFailure(6, 503)
    denied.resourceFailure(3, 403)
    denied.resourceFailure(4)
    check(denied.remaining(39_913) == 0L)
    check(denied.snapshot(39_913)["http"] == 403 && denied.snapshot(39_913)["failures"] == 3)
    val overlap = frameWithScripts()
    overlap.beginProbe(5000)
    overlap.challenge(30_000)
    overlap.endProbe(30_500, 3)
    check(overlap.remaining(60_000) == 500L)
    check(MusicPageLoad().snapshot(0)["probe_ms"] == 0L)
    println("Music login viewport, callback timing, browser trace, cleanup and error isolation passed")
}
