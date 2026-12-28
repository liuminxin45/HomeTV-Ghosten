// Offline geometry checks in the same coordinate space as the TV cursor.
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const assert = require('node:assert/strict')
const source = fs.readFileSync(path.resolve(__dirname,
  '../android/app/src/living/kotlin/com/ghosten/player/MusicPhoneLogin.kt'), 'utf8')
const script = new vm.Script(source.split('const val BUTTON = """')[1].split('"""')[0])
function locate(option = {}) {
  const rect = {left: 30, width: 360, top: 460, height: 48, ...option.rect}
  const button = {
    disabled: !!option.disabled, textContent: option.caption ?? '手机号登录',
    getBoundingClientRect: () => rect,
    contains: element => element === button,
    get value() { assert.fail('no field access') },
    click() { assert.fail('no actions') }
  }
  const document = {
    querySelectorAll: s => {
      assert.equal(s, 'button')
      return Array(option.count ?? 1).fill(button)
    },
    elementFromPoint: (x,y) => x >= 0 && x < 420 && y >= 0 && y < 740 && !option.occluded ? button : null
  }
  const location = {origin:'https://music.163.com',pathname:'/m/login',...option.location}
  return script.runInNewContext({location, document, innerWidth:420, innerHeight:740,
    getComputedStyle: () => ({visibility:'visible',opacity:'1',...option.style})})
}
assert.deepEqual([...locate()], [0.5,484/740])
assert.deepEqual([...locate({rect:{left:-1,width:422}})], [0.5,484/740])
for (const option of [
  {disabled:true},{count:0},{count:2},{style:{visibility:'hidden'}},{style:{opacity:'0'}},
  {caption:'确认登录'},{caption:'获取验证码'},{caption:'同意'},{caption:'登录'},{occluded:true},
  {rect:{top:770}},{rect:{width:12}},{rect:{height:0}},
  {location:{origin:'https://other.invalid'}},{location:{pathname:'/m/login/verify'}}
]) assert.equal(locate(option),null)
console.log('Mobile welcome page, safe positioning and 15 negative checks passed')
