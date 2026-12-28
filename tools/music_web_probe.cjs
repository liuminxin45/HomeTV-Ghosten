// Optional local Chromium smoke test. No account, QR values, screenshots, media
// requests, service responses or credentials are collected. Supply an existing
// Playwright installation and Chromium executable. Do not run on a timer.
const fs = require('node:fs')
const path = require('node:path')
const assert = require('node:assert/strict')
const { chromium } = require(process.env.PLAYWRIGHT_CORE || 'playwright-core')

// With --hold-image a pending non-media image keeps the load event from firing.
// This reproduces the old onPageFinished gate even when the official QR is live.
async function probe() {
  const delayImage = process.argv.includes('--hold-image')
  const tv = process.argv.includes('--tv')
  const slow = process.argv.includes('--slow-tv')
  assert(!slow || tv)
  const layout = fs.readFileSync(path.resolve(__dirname,
    '../android/app/src/living/kotlin/com/ghosten/player/MusicLoginLayout.kt'), 'utf8')
  const width = Number(layout.match(/const val CSS_WIDTH = (\d+)/)[1])
  const height = Number(layout.match(/const val CSS_HEIGHT = (\d+)/)[1])
  const maxWait = Number(layout.match(/const val MAX_WAIT_MS = ([\d_]+)L/)[1].replaceAll('_', ''))
  const density = tv ? 2 : 1.5
  const native = fs.readFileSync(path.resolve(__dirname,
    '../android/app/src/living/kotlin/com/ghosten/player/MusicWebLogin.kt'), 'utf8')
  const form = native.split('private const val FORM = """')[1].split('"""')[0]
  const entry = native.match(/const val ENTRY = "([^"]+)"/)[1]
  const ua = native.match(/userAgentString = "([^"]+)"/)[1]
  const domains = Array.from(native.match(/val domains = listOf\(([^)]+)\)/)[1].matchAll(/"([^"]+)"/g), x => x[1])
  const media = new RegExp(native.match(/val media = Regex\("""([^"]+)"""/)[1], 'i')
  assert.equal(entry, 'https://music.163.com/#/download')
  const nav = native.split('private const val NAV = """')[1].split('"""')[0].trim()
  const browser = await chromium.launch({
    executablePath: process.env.CHROMIUM_BIN, headless: true, chromiumSandbox: true,
    args: ['--mute-audio', '--headless=new']
  })
  let metrics = () => ({ tv, slow, started: false })
  const cutoff = setTimeout(() => browser.close().catch(() => {}), slow ? maxWait + 7000 : 26000)
  try {
    // Mobile emulation may silently widen a small window to a desktop layout.
    // The TV's useWideViewPort=false supplies a fixed CSS viewport instead.
    const page = await browser.newPage({
      viewport: { width, height }, isMobile: !tv, hasTouch: true, deviceScaleFactor: density,
      serviceWorkers: 'block', userAgent: ua.replace('$engine','Chrome/119.0.6045.141')
    })
    let keys = 0, polls = 0, visible = 0, loaded = false, held = false
    let readyBeforeLoad = false, firstFormMs = null, openedMs = null
    let firstKeyMs = null, firstScriptMs = null, firstFrameMs = null
    let longestProbeMs = 0, childReady = 0, viewportChecked = false
    let scripts = 0, probeAt = null, keyStatus = 0, failedRequests = 0, returnedProbes = 0
    const officialStart = request => {
      const u = new URL(request.url())
      return u.origin === 'https://music.163.com' && u.pathname.endsWith('/login/qrcode/unikey')
    }
    page.on('response', response => {
      if (officialStart(response.request())) keyStatus = response.status()
    })
    page.on('requestfailed', request => {
      if (officialStart(request)) failedRequests++
    })
    metrics = () => ({ tv, slow, formChecks: visible, officialStarts: keys, officialChecks: polls,
      scripts, firstScriptMs, firstFrameMs, firstKeyMs, firstFormMs, longestProbeMs,
      keyStatus, failedRequests, returnedProbes, openedMs,
      pendingMs: probeAt === null ? 0 : Date.now() - probeAt, childReady, readyBeforeLoad })
    if (slow) {
      const cdp = await page.context().newCDPSession(page)
      await cdp.send('Emulation.setCPUThrottlingRate', { rate: 6 })
    }
    page.on('load', () => { loaded = true })
    await page.route('**/*', route => {
      const req = route.request()
      const u = new URL(req.url())
      if (u.protocol !== 'https:' || u.port || u.username || u.password || req.resourceType() === 'media' ||
          media.test(u.pathname) || !domains.some(d => u.hostname === d || u.hostname.endsWith('.'+d))) {
        return route.fulfill({ status: 200, contentType: 'text/plain', body: '' })
      }
      if (/\.js$/i.test(u.pathname)) {
        scripts++
        firstScriptMs ??= Date.now() - started
      }
      if (u.hostname === 'music.163.com') {
        if (u.pathname === '/login') firstFrameMs ??= Date.now() - started
        if (u.pathname.endsWith('/login/qrcode/unikey')) {
          firstKeyMs ??= Date.now() - started
          keys++
        }
        if (u.pathname.endsWith('/login/qrcode/client/login')) polls++
      }
      if (delayImage && !held && req.resourceType() === 'image' && !u.pathname.includes('qrcode')) {
        held = true
        return // remain pending until browser.close()
      }
      return route.continue()
    })
    const started = Date.now()
    await page.goto(entry, {waitUntil: 'commit', timeout: 18000})
    const budgetMs = slow ? maxWait : 18000
    while (Date.now() - started < budgetMs) {
      // The long allowance is for the renderer before the first request.
      // Never spend five minutes waiting on a failed official request.
      assert.equal(failedRequests, 0)
      if (firstKeyMs !== null && !polls && firstFormMs === null) {
        assert(Date.now() - started - firstKeyMs < 30000)
      }
      await page.waitForTimeout(600)
      probeAt = Date.now()
      if (openedMs === null && keys === 0) {
        if (await page.evaluate(nav + '(false)')) {
          openedMs = Date.now() - started
          assert.equal(await page.evaluate(nav + '(true)'), true)
        }
        probeAt = null
        continue
      }
      const rect = await page.evaluate(form)
      longestProbeMs = Math.max(longestProbeMs, Date.now() - probeAt)
      probeAt = null
      returnedProbes++
      if (rect !== null && !Array.isArray(rect)) {
        assert([-1,-2,-3].includes(rect))
        childReady = Math.max(-rect, childReady)
      }
      if (tv && !viewportChecked) {
        viewportChecked = true
        const [w,h,dpr] = await page.evaluate(() => [innerWidth, innerHeight, devicePixelRatio])
        assert.deepEqual([w,h], [width, height])
        // Chromium 119 may report 2.0000000298023224 for a 2x viewport.
        assert(Math.abs(dpr - density) < 0.00001)
      }
      if (Array.isArray(rect)) {
        const [x,y,w,h] = rect
        assert(x >= 0 && y >= 0 && w >= 440 && h >= 300 && x+w <= 1180 && y+h <= 760)
        if (!loaded) readyBeforeLoad = true
        firstFormMs ??= Date.now() - started
        visible++
      }
      if (keys && visible >= 2 && polls >= 2) break
    }
    assert(keys === 1 && visible >= 2 && polls >= 2)
    assert(openedMs !== null && firstFrameMs === null && keyStatus === 200)
    assert(firstFormMs < (slow ? maxWait : 18000))
    assert(firstKeyMs !== null)
    if (slow) assert([firstScriptMs, firstFrameMs].some(t => t !== null && t < 18000))
    if (delayImage) assert(held && readyBeforeLoad && !loaded)
  } finally {
    clearTimeout(cutoff)
    // Always emit the numeric milestones, never the URL, page, or exception.
    console.log(metrics())
    await browser.close()
  }
}

probe().catch(() => {
  console.error('The official QR form or its anonymous checks were not verified.')
  process.exitCode = 1
})
