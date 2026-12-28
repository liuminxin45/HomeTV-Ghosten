// First screen only. Never enter a number, request a code, click a button or save a page.
const fs = require('node:fs')
const path = require('node:path')
const assert = require('node:assert/strict')
const { chromium } = require(process.env.PLAYWRIGHT_CORE || 'playwright-core')
const read = name => fs.readFileSync(path.resolve(__dirname,
  '../android/app/src/living/kotlin/com/ghosten/player/' + name + '.kt'), 'utf8')
async function test() {
  const policy = read('MusicWebLogin')
  const phone = read('MusicPhoneLogin')
  const geometry = phone.split('const val BUTTON = """')[1].split('"""')[0].trim()
  const entry = phone.match(/const val ENTRY = "([^"]+)"/)[1]
  const domains = Array.from(policy.match(/val domains = listOf\(([^)]+)\)/)[1].matchAll(/"([^"]+)"/g), x => x[1])
  const media = new RegExp(policy.match(/val media = Regex\("""([^"]+)"""/)[1], 'i')
  assert.equal(entry, 'https://music.163.com/m/login')
  assert(!/\.click\(|\.value\b|\.submit\(|document\.cookie|innerHTML/.test(geometry))
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_BIN,
    headless: true, chromiumSandbox: true, args: ['--mute-audio','--headless=new'] })
  try {
    for (const slow of [false, true]) {
      const page = await browser.newPage({ viewport: {width: 420, height: 740}, hasTouch: true,
        isMobile: true, deviceScaleFactor: 2, serviceWorkers: 'block',
        userAgent: 'Mozilla/5.0 (Linux; Android 11; Android TV; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/119.0.6045.141 ' + (slow ? '' : 'Mobile ') + 'Safari/537.36' })
      if (slow) await (await page.context().newCDPSession(page)).send('Emulation.setCPUThrottlingRate',{rate:6})
      let actions = 0
      await page.route('**/*', route => {
        const req = route.request(), u = new URL(req.url())
        if (/qrcode|captcha\/sent|sms\/send/i.test(u.pathname)) {
          actions++
          return route.abort()
        }
        if (u.protocol !== 'https:' || u.port || u.username || u.password || req.resourceType() === 'media' ||
            media.test(u.pathname) || !domains.some(d => u.hostname === d || u.hostname.endsWith('.' + d)) ||
            (req.isNavigationRequest() && req.frame() === page.mainFrame() && u.origin + u.pathname !== entry))
          return route.fulfill({ status: 200, contentType: 'text/plain', body: '' })
        return route.continue()
      })
      const start = Date.now()
      const response = await page.goto(entry,{waitUntil:'commit', timeout:15000})
      assert.equal(response.status(), 200)
      const pt = await (await page.waitForFunction(geometry, null, {timeout:25000, polling:250})).jsonValue()
      assert.equal(pt.length,2)
      assert(pt.every(f => f > 0 && f < 1))
      assert.equal(actions,0)
      console.log({slow, visible:true, elapsed:Date.now()-start, actions})
      await page.context().close()
    }
  } finally { await browser.close() }
}
test().catch(e => { console.error('Anonymous first screen failed', e.name); process.exitCode=1 })
