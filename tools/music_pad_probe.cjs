// Offline only. The URL is a random loopback fixture, supplied on stdin.
const {chromium} = require(process.env.PLAYWRIGHT_CORE || 'playwright-core')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
async function probe() {
  const url=new URL(fs.readFileSync(0,'utf8').trim())
  assert.equal(url.hostname,'127.0.0.1')
  const browser=await chromium.launch({executablePath:process.env.CHROMIUM_BIN,headless:true,chromiumSandbox:true,
    args:['--mute-audio','--headless=new']})
  const output=path.resolve('build/music-3169-checks')
  fs.mkdirSync(output,{recursive:true})
  try {
    const page=await browser.newPage({viewport:{width:390,height:844},hasTouch:true,isMobile:true,
      deviceScaleFactor:1,serviceWorkers:'block'})
    await page.route('**/*',r=>new URL(r.request().url()).origin===url.origin?r.continue():r.abort())
    let jsErrors=0
    page.on('pageerror',()=>jsErrors++)
    await page.goto(url.href)
    await page.waitForSelector('#pad.ready',{timeout:7000})
    assert.equal(new URL(page.url()).hash,'')
    for(const [width,height] of [[390,844],[320,568],[844,390],[1360,860]]) {
      await page.setViewportSize({width,height})
      await page.waitForTimeout(220)
      const ok=await page.evaluate(()=>{
        const d=document.documentElement, r=document.querySelector('#pad').getBoundingClientRect()
        return d.scrollWidth<=innerWidth+1 && d.scrollHeight<=innerHeight+1 && r.width>200 && r.height>167 &&
          document.querySelector('footer').getBoundingClientRect().bottom<=innerHeight &&
          !document.querySelector('input,textarea,iframe,form')
      })
      assert(ok,'layout '+width)
      await page.screenshot({path:path.join(output,'touch-'+width+'.png'),fullPage:true})
    }
    await page.setViewportSize({width:390,height:844})
    await page.locator('#pad').tap()
    await page.mouse.move(110,300)
    await page.mouse.down()
    await page.mouse.move(145,320,{steps:3})
    await page.mouse.up()
    await page.mouse.down()
    await page.waitForTimeout(390)
    await page.mouse.move(202,317,{steps:4})
    await page.mouse.up()
    await page.locator('#keys').tap()
    await page.waitForTimeout(160)
    await page.locator('#leave').tap()
    await page.getByText('连接已结束').waitFor({timeout:3000})
    assert.equal(jsErrors,0)
    console.log('Four layouts and controller gestures passed')
  } finally {await browser.close()}
}
probe().catch(e=>{console.error('Controller probe failed',e.name, (e.stack||'').split('\n').find(x=>x.includes('music_pad_probe.cjs')));process.exitCode=1})
