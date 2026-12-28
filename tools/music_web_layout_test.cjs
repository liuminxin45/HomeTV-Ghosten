// Run the exact read-only WebView geometry expression offline. No page values,
// account state, images, remote requests or browser installation are needed.
const fs = require('node:fs')
const vm = require('node:vm')
const path = require('node:path')
const assert = require('node:assert/strict')
const source = fs.readFileSync(path.resolve(__dirname,
  '../android/app/src/living/kotlin/com/ghosten/player/MusicWebLogin.kt'), 'utf8')
const expression = new vm.Script(source.split('private const val FORM = """')[1].split('"""')[0])

function node(left, top, width, height, parentElement = null) {
  return { parentElement, getBoundingClientRect: () =>
    ({left, top, width, height, right: left + width, bottom: top + height}) }
}
function doc(canvases = [], frames = []) {
  return {
    querySelectorAll(selector) {
      if (selector === 'iframe') return frames
      assert.equal(selector, 'canvas, img[alt*="二维码"]')
      return canvases
    }
  }
}
function frame(contentDocument, width = 1060) {
  return {...node(20, 8, width, 700), contentDocument, clientTop: 0, clientLeft: 0}
}
function measure(document, innerWidth = 1180, origin = 'https://music.163.com') {
  const value = expression.runInNewContext({document, innerWidth, location: {origin}}, {timeout: 1000})
  return Array.isArray(value) ? Array.from(value) : value
}

const form = node(300, 219, 540, 394)
const body = node(301, 227, 538, 313, form)
const square = node(566, 298, 160, 160, body)
const other = node(10, 10, 140, 140)
const login = doc([other, square])
// Unrelated first canvas, cross-origin subframe, hidden subframe and a later login frame.
assert.deepEqual(measure(doc([], [frame(null), frame(login, 0), frame(login)])), [320, 227, 540, 394])
assert.deepEqual(measure(login), [300, 219, 540, 394])
assert.deepEqual(measure(login, 1000), [354, 258, 637, 465])
assert.equal(measure(doc()), null)
assert.equal(measure(doc([], [frame(login, 0)])), null)
assert.equal(measure(doc([node(560, 300, 80, 12, form)])), null)
assert.equal(measure(doc([node(0, 0, 120, 120, form)])), null)
assert.equal(measure(login, 520), null)
assert.equal(measure(login, 0), null)
assert.equal(measure(login, 1180, 'https://example.invalid'), null)
assert.equal(measure(doc([{...square,tagName:'IMG',naturalWidth:0}])), null)
assert.deepEqual(measure(doc([{...square,tagName:'IMG',naturalWidth:144}])), [300,219,540,394])
assert.deepEqual(measure(doc([square],[{...frame(null),get contentDocument(){throw Error()}}])), [300,219,540,394])
// On the 320 dpi TV the old 1180x760 physical view could be only
// 590x380 CSS pixels. The real 540x394 login box extends below that window.
const official = node(320,227,540,394)
const marker = node(514,321,152,152,official)
assert.equal(measure(doc([marker]),590),null)
assert.deepEqual(measure(doc([marker]),1180),[320,227,540,394])
assert.match(source,/MusicLoginLayout\(activity\.resources\.displayMetrics\.density\)/)
assert.match(source,/frame\.addView\(web, FrameLayout\.LayoutParams\(viewport\.width, viewport\.height\)\)/)
assert.match(source,/web\.setInitialScale\(0\)/)
assert.match(source,/viewport\.toPixels\(/)
// The only non-geometry signal is a bounded number. Never read the body,
// query, login challenge, cookies, text or media.
for (const [state, expected] of [['loading',-1], ['interactive',-2], ['complete',-3]]) {
  const child = {...doc(), readyState: state, location: {
    origin: 'https://music.163.com', pathname: '/login',
    get search() { throw new Error('must not read query') }
  }}
  assert.equal(measure(doc([], [frame(child)])), expected)
  assert.equal(measure(doc([], [frame({...child,location:{origin:'https://example.invalid',pathname:'/login'}})])),null)
  assert.deepEqual(measure(doc([], [frame(child),frame(login)])), [320,227,540,394])
}
let layouts = 0
const empty = { ...frame(doc()), getBoundingClientRect() { layouts++; return {} } }
assert.equal(measure(doc([], [empty])), null)
assert.equal(layouts, 0)
const nav = source.split('private const val NAV = """')[1].split('"""')[0]
function activate(opts = {}) {
  let clicks = 0
  const link = {
    textContent: opts.label ?? '登录',
    getAttribute: () => opts.href,
    hasAttribute: name => opts.attribute === name,
    getBoundingClientRect: () => ({left:1090, top:opts.top ?? 26, right:1118, bottom:42, width:28, height:16}),
    contains: e => e === link,
    click: () => { clicks++ }
  }
  const document = {
    readyState: opts.state ?? 'interactive',
    querySelector: q => q === '[role="dialog"]' && opts.dialog,
    querySelectorAll: q => {
      assert.equal(q, '#g-topbar a[data-action="login"]')
      return Array(opts.count ?? 1).fill(link)
    },
    elementFromPoint: () => opts.covered ? {} : link
  }
  const window = {}
  window.top = opts.frame ? {} : window
  const location = {origin:opts.origin ?? 'https://music.163.com', pathname:'/', hash:opts.hash ?? '#/download'}
  const result = new vm.Script(nav + (opts.check ? '(false)' : '(true)')).runInNewContext(
    { document, window, innerWidth:1180, location }, {timeout:1000})
  return [result, clicks]
}
assert.deepEqual(activate({check:true}), [true,0])
assert.deepEqual(activate(), [true,1])
for (const invalid of [{label:'确认登录'}, {label:'下载'}, {count:2}, {count:0}, {dialog:true},
  {attribute:'target'}, {attribute:'download'}, {attribute:'onclick'}, {covered:true}, {state:'loading'},
  {frame:true}, {href:'/login'}, {origin:'https://example.invalid'}, {hash:'#/login'}, {top:-5}]) {
  assert.deepEqual(activate(invalid), [false,0])
}
const panel = {querySelector: q => q === '[role="dialog"]' ? doc([marker]) : null}
const measureTop = document => expression.runInNewContext({
  document, innerWidth:1180, location:{origin:'https://music.163.com', hash:'#/download'}
})
assert.deepEqual(Array.from(measureTop(panel)), [320,227,540,394])
assert.equal(measureTop({querySelector:()=>null, ...doc([marker])}), null)
console.log('Official form, isolated dialog and top-bar entry: 45 offline scenarios passed')
