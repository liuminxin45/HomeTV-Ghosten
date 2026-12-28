// Offline phone UI served only by the temporary TV controller.
const musicPadPage = r'''
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="dark">
<title>电视触控板</title>
<style>
:root{--ink:#f7f8ff;--muted:#b6becc;--wash:#ffffff12;--accent:#a8d9ff;--ease:180ms cubic-bezier(.22,1,.36,1)}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
body{margin:0;background:#101116;color:var(--ink);font:16px/1.5 -apple-system,BlinkMacSystemFont,"PingFang SC",system-ui,sans-serif}
main{max-width:510px;width:100%;height:100vh;height:100dvh;min-height:480px;margin:auto;display:flex;flex-direction:column;
padding: max(24px,env(safe-area-inset-top)) 21px max(18px,env(safe-area-inset-bottom));gap:18px}
header,footer,button{display:flex;align-items:center}
header{gap:12px;padding:0 4px}
h1,p{margin:0}
h1{font-size:21px;letter-spacing:.02em;font-weight:640}
header p{color:var(--muted);font-size:14px;margin-top:3px}
svg{width:25px;height:25px;stroke:currentColor;fill:none;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round;flex-shrink:0}
header svg{width:34px;height:34px;color:var(--accent)}
button{justify-content:center;gap:7px;min-height:54px;flex:1;cursor:pointer;color:var(--ink);background:var(--wash);
border:0;border-radius:27px;font:inherit;transition:transform var(--ease),opacity var(--ease)}
button:disabled{opacity:.36;cursor:default}
button:enabled:active{transform:scale(.96)}
button:focus-visible,#pad:focus-visible{outline:3px solid var(--accent);outline-offset:4px}
#pad{position:relative;flex:1;display:flex;align-items:center;justify-content:center;overflow:hidden;text-align:center;
background:linear-gradient(150deg,#272a34,#191b22);border-radius:36px;box-shadow:inset 0 1px 1px #fff2,inset 0 0 0 1px #ffffff0c;
touch-action:none;user-select:none;-webkit-user-select:none;-webkit-touch-callout:none}
#pad.ready{background:radial-gradient(circle,#ffffff16 1px,transparent 1.5px) center/22px 22px,linear-gradient(145deg,#292e38,#1e2028);cursor:crosshair}
#copy{position:relative;padding:16px 22px;pointer-events:none;transition:opacity var(--ease)}
#pad.active #copy{opacity:.15}
#halo{position:absolute;left:-66px;top:-66px;width:132px;height:132px;opacity:0;transition:opacity var(--ease);pointer-events:none;
background:radial-gradient(circle,#fff 0 4px,#add9ff66 5px,#a6cbff26 21%,#aacfff00 70%)}
#pad.active #halo{opacity:1}
#hero{display:block;font-size:21px;line-height:1.4;font-weight:600}
#help{color:var(--muted);font-size:14px;line-height:1.8;margin:9px auto 0;max-width:20em}
#pad.pair #hero{color:var(--accent);font-variant-numeric:tabular-nums;font-size:44px;letter-spacing:.14em;padding-left:.14em}
footer{gap:12px}
#keys{background:var(--ink);color:#14151a}
#note{text-align:center;font-size:14px;color:var(--muted)}
@media(max-height:580px) and (orientation:landscape){main{max-width:870px;display:grid;height:100dvh;min-height:296px;
grid-template-columns:minmax(0,1.4fr) minmax(215px,1fr);grid-template-rows:1fr auto 1fr;padding:16px max(22px,env(safe-area-inset-left));gap:10px 24px}
#pad{grid-column:1;grid-row:1/4}header,footer,#note{grid-column:2}footer{flex-direction:column;align-items:stretch;gap:8px}button{min-height:45px}}
@media(prefers-reduced-motion:reduce){*{transition:none!important}}
</style>
</head>
<body>
<main>
<header>
<svg viewBox="0 0 36 36" aria-hidden="true"><rect x="2" y="5" width="32" height="22" rx="5"/><path d="M13 31h10M12 18v-4m4 7V11m4 9v-8m4 6v-4"/></svg>
<div><h1>电视触控板</h1><p id="state" role="status">正在连接电视</p></div>
</header>
<div id="pad" tabindex="0" role="button" aria-label="滑动移动光标，轻点选择，按住再滑动可拖拽">
<div id="halo"></div><div id="copy"><strong id="hero">正在连接</strong><p id="help">请与电视连接同一个家庭网络</p></div>
</div>
<footer>
<button id="keys" disabled><svg viewBox="0 0 24 24" aria-hidden="true"><rect x="2" y="5" width="20" height="14" rx="3"/><path d="M6 9h.1M10 9h.1M14 9h.1M18 9h.1M6 12h.1M10 12h.1M14 12h.1M18 12h.1M9 15h6"/></svg>数字键盘</button>
<button id="leave" disabled><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M10 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h4m5-13 5 5-5 5M9 12h11"/></svg>断开连接</button>
</footer>
<p id="note">只在电视上输入手机号和验证码</p>
</main>
<script>
'use strict';
const $=name=>document.getElementById(name);
const pad=$('pad'),halo=$('halo'),keys=$('keys'),leave=$('leave');
const secret=location.hash.slice(1);
try{history.replaceState(null,'',location.pathname)}catch(_){}
let link,ready=false,done=false,track=null,raf=0,timeout;
function show(kind,state,heading,help){
  pad.className=kind;$('state').textContent=state;$('hero').textContent=heading;$('help').textContent=help;
}
function stop(){
  if(done)return;
  done=true;clearTimeout(timeout);
  if(track)clearTimeout(track.hold);
  cancelAnimationFrame(raf);track=null;
  keys.disabled=leave.disabled=true;
  if(link)link.close();
  show('','未连接',ready?'连接已结束':'无法连接电视',ready?'可继续使用电视遥控器，或返回账号页重新连接':'请确认在同一家庭网络，用系统相机重新扫电视上的触控码');
  ready=false;
}
function send(s){
  if(!ready)return;
  if(!link||link.readyState!==1||link.bufferedAmount>1024){stop();return}
  link.send(s);
}
function begin(){
  if(!/^[A-Za-z0-9_-]{32}$/.test(secret))return stop();
  try{link=new WebSocket('ws://'+location.host+'/gesture','touch-'+secret)}catch(_){return stop()}
  timeout=setTimeout(stop,9500);
  link.onclose=link.onerror=stop;
  link.onmessage=e=>{
    if(done)return;
    clearTimeout(timeout);
    if(/^pair:[0-9]{4}$/.test(e.data)){
      show('pair','等待电视确认',e.data.slice(5),'请核对电视上的配对码，用电视遥控器按确定');
      timeout=setTimeout(stop,42000);leave.disabled=false;
    }else if(e.data==='ready'){
      ready=true;keys.disabled=leave.disabled=false;
      show('ready','已连接 · 音乐登录','滑动移动光标','轻点选择，按住再滑动可拖拽');
    }else stop();
  };
}
function mark(e){
  const r=pad.getBoundingClientRect();
  halo.style.transform='translate3d('+(e.clientX-r.left)+'px,'+(e.clientY-r.top)+'px,0)';
}
function flush(){
  raf=0;if(!track)return;
  const clip=x=>Math.max(-250,Math.min(250,Math.round(x)));
  const x=clip(track.dx),y=clip(track.dy);
  track.dx-=x;track.dy-=y;
  if(x||y)send('m,'+x+','+y);
}
function move(e){
  const t=track;
  if(!t||t.id!==e.pointerId)return;
  mark(e);
  if(!t.moved&&!t.drag&&Math.hypot(e.clientX-t.x,e.clientY-t.y)<4)return;
  t.moved=true;clearTimeout(t.hold);
  const scale=1020/Math.max(210,Math.min(410,pad.clientWidth));
  t.dx+=(e.clientX-t.x)*scale;t.dy+=(e.clientY-t.y)*scale*.58;
  t.x=e.clientX;t.y=e.clientY;
  if(!raf)raf=requestAnimationFrame(flush);
}
function finish(e,cancel){
  if(!track||track.id!==e.pointerId)return;
  const t=track;clearTimeout(t.hold);
  if(!cancel)move(e);
  cancelAnimationFrame(raf);raf=0;
  if(!cancel)flush();
  track=null;pad.classList.remove('active');
  if(t.drag)send(cancel?'cancel':'release');
  else if(!cancel&&!t.moved)send('tap');
}
pad.oncontextmenu=e=>e.preventDefault();
pad.onpointerdown=e=>{
  if(!ready||track||!e.isPrimary||e.button!==0)return;
  pad.setPointerCapture(e.pointerId);mark(e);pad.classList.add('active');
  track={id:e.pointerId,x:e.clientX,y:e.clientY,dx:0,dy:0};
  track.hold=setTimeout(()=>{if(track&&!track.moved){track.drag=true;send('drag')}},330);
};
pad.onpointermove=move;
pad.onpointerup=e=>finish(e,false);
pad.onpointercancel=pad.onlostpointercapture=e=>finish(e,true);
pad.onkeydown=e=>{if(!e.repeat&&(e.key==='Enter'||e.key===' ')){e.preventDefault();send('tap')}};
keys.onclick=()=>{if(!track)send('keys')};
leave.onclick=stop;
window.addEventListener('pagehide',stop);
document.addEventListener('visibilitychange',()=>{if(document.hidden&&track)finish({pointerId:track.id},true)});
begin();
</script>
</body>
</html>
''';
