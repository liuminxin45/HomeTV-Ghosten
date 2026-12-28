// Run from the generated preview directory with Node, Playwright and Edge.
const {chromium}=require(process.env.PWM || 'playwright'),path=require('node:path'),{pathToFileURL}=require('node:url'); (async()=>{ const b=await chromium.launch({channel:'msedge',headless:true,args:['--disable-background-networking','--disable-component-update']});try{const page=await b.newPage({viewport:{width:1200,height:800}});const uri=name=>pathToFileURL(path.resolve(name)).href;page.on('pageerror',e=>console.log('Error:',e.message));
const assert=require('node:assert/strict');const bad=[];page.on('pageerror',e=>bad.push(e.message));page.on('request',r=>{if(/^https?:/.test(r.url()))bad.push('external')});
const shot=async label=>{await page.waitForTimeout(650);await page.evaluate(async()=>{await Promise.all(Array.from(document.images).map(i=>i.decode()));await Promise.allSettled(document.getAnimations().map(a=>a.finished))});await page.screenshot({path:label+'.jpg',quality:95})};
const keys=async (...seq)=>{for(const k of seq)await page.keyboard.press(k)};
const hot=async id=>{const x=await page.locator('.hot').evaluateAll(a=>a.map(t=>t.dataset.id));assert.deepEqual(x,[id]);};
await page.setViewportSize({width:1280,height:720});await page.goto(uri("Ghosten-2.6.html"));await page.evaluate(()=>document.fonts.ready);
await hot('a0');await shot('home');await keys('ArrowDown','ArrowDown');await hot('r1-0');await shot('updates');
await keys('ArrowUp','ArrowRight','m');await hot('m0');await keys('ArrowDown','ArrowDown','ArrowDown');await hot('m3');await shot('follow');
await keys('Enter');await hot('r0-1');await keys('m','ArrowDown','Enter');await hot('a0');await shot('detail');
await keys('ArrowRight','Enter');await hot('r0-1');await keys('ArrowDown');await hot('r1-0');await shot('cast');await keys('Escape','Escape');await hot('r0-1');
await keys('1','ArrowLeft');await hot('nav0');await shot('sidebar');await keys('ArrowDown');await hot('nav1');await keys('ArrowRight');await hot('g0');await shot('library');await keys('ArrowDown','ArrowRight','Enter','Escape');await hot('g7');await keys('Escape','ArrowUp','ArrowRight');await hot('a0');
await keys('ArrowRight','ArrowRight','ArrowRight','Enter');await hot('a3');await shot('next');
await keys('1');await page.keyboard.down('Enter');await page.waitForTimeout(600);await page.keyboard.up('Enter');await hot('m0');await keys('Escape','Enter');await hot('m0');await keys('Escape');await hot('a0');await keys('4','ArrowRight','ArrowRight','Enter');await hot('a2');await keys('7');await shot('drama');await keys('9');await shot('fallback');
await keys('1');await page.setViewportSize({width:390,height:844});await shot('mobile');await page.locator('[data-shot="2"]').click();await hot('r1-0');await page.locator('[data-key="Up"]').click();await hot('r0-0');
await page.emulateMedia({reducedMotion:'reduce'});await keys('1','ArrowDown','ArrowRight');await hot('r0-1');await page.waitForTimeout(50);
console.log(await page.evaluate(()=>document.getAnimations().map(a=>[a.transitionProperty,a.effect.target.id,a.effect.target.className])));assert.equal(await page.evaluate(()=>document.getAnimations().length),0);assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),390);
assert.deepEqual(bad,[]);console.log('PASS keyboard, overlay, follow, focus restoration, long press, reduced motion, mobile, local assets')
} finally{ await b.close();}})().catch(e=>{console.error(e);process.exit(1)})
