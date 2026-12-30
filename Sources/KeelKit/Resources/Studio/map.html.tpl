<!doctype html>
<!-- Written by keel studio. -->
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>__TITLE__ — architecture map</title>
<style>
:root{--bg:#0d1117;--panel:#161b22;--line:#30363d;--text:#e6edf3;--dim:#8b949e;--out:#58a6ff;--in:#ff9f43;--reach:#ffd166}
*{box-sizing:border-box}html,body{height:100%;margin:0;background:var(--bg);color:var(--text);font:13px -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif}
#app{display:grid;grid-template-columns:270px 1fr 330px;height:100%}
aside{background:var(--panel);overflow:auto;padding:14px}
#left{border-right:1px solid var(--line)}#right{border-left:1px solid var(--line)}
h1{font-size:15px;margin:0 0 2px}h2{font-size:11px;letter-spacing:.06em;text-transform:uppercase;color:var(--dim);margin:18px 0 6px}
.sub{color:var(--dim);font-size:12px}
input[type=search]{width:100%;padding:8px 10px;border-radius:8px;border:1px solid var(--line);background:var(--bg);color:var(--text);font-size:13px}
.chip{display:flex;align-items:center;gap:8px;padding:5px 6px;border-radius:6px;cursor:pointer;user-select:none}
.chip:hover{background:#21262d}.chip.off{opacity:.4}.dot{width:10px;height:10px;border-radius:50%;flex:none}
.chip .n{margin-left:auto;color:var(--dim)}
label.row{display:flex;gap:8px;align-items:center;padding:4px 2px;cursor:pointer}
.flow{display:flex;justify-content:space-between;padding:3px 0;color:var(--dim);font-size:12px}.flow b{color:var(--text);font-weight:500}
#stage{position:relative;min-width:0;overflow:hidden}canvas{display:block;width:100%;height:100%;cursor:grab}canvas.drag{cursor:grabbing}
#bar{position:absolute;top:10px;left:10px;display:flex;gap:6px;flex-wrap:wrap}
#bar button{background:#161b22e6;color:var(--text);border:1px solid var(--line);border-radius:8px;padding:6px 10px;font-size:12px;cursor:pointer}
#bar button:hover{background:#21262d}#bar button.on{border-color:var(--out);color:var(--out)}
#tip{position:absolute;pointer-events:none;background:#000c;border:1px solid var(--line);padding:5px 8px;border-radius:6px;font-size:12px;display:none;max-width:280px}
#hint{position:absolute;left:12px;bottom:10px;color:var(--dim);font-size:12px;background:#0d1117cc;padding:4px 8px;border-radius:6px}
.badge{display:inline-block;font-size:11px;padding:1px 7px;border-radius:10px;background:#21262d;color:var(--dim);margin-right:4px}
.title{font-size:16px;font-weight:600;margin:4px 0 6px;word-break:break-all}
.reach{margin:10px 0;padding:10px;border-radius:8px;background:#ffd16616;border:1px solid #ffd16655}.reach b{color:var(--reach);font-size:18px}
.list{margin:0;padding:0;list-style:none}.list li{padding:5px 6px;border-radius:6px;cursor:pointer;display:flex;gap:6px;align-items:baseline}
.list li:hover{background:#21262d}.list .k{color:var(--dim);font-size:11px;margin-left:auto;white-space:nowrap}
.loc{color:var(--dim);font-size:12px;font-family:ui-monospace,Menlo,monospace;word-break:break-all}
.empty{color:var(--dim);padding:20px 0;line-height:1.5}
.lg{display:flex;gap:12px;flex-wrap:wrap;font-size:12px;color:var(--dim)}.lg i{display:inline-block;width:18px;height:3px;vertical-align:middle;margin-right:5px;border-radius:2px}
.lg s{display:inline-block;width:9px;height:9px;background:var(--dim);vertical-align:middle;margin-right:5px;text-decoration:none}
</style></head>
<body><div id="app">
<aside id="left">
  <h1 id="pname"></h1><div class="sub" id="psub"></div>
  <h2>Start here</h2><ul class="list" id="start"></ul>
  <h2>Find a type</h2><input id="q" type="search" placeholder="Search types…  (Enter to open)" autocomplete="off">
  <h2>Modules</h2><div id="mods"></div>
  <h2>Links shown</h2>
  <label class="row"><input type="checkbox" id="structural"> Only structural (properties, parameters, returns, inits)</label>
  <h2>How modules use each other</h2><div id="flow"></div>
  <h2>Legend</h2>
  <div class="lg"><span><i style="background:var(--out)"></i>depends on</span><span><i style="background:var(--in)"></i>used by</span><span><i style="background:var(--reach)"></i>could be affected</span></div>
  <div class="lg" style="margin-top:8px"><span>● view / other</span><span>◆ persistence</span><span>■ coordinator</span></div>
</aside>
<div id="stage"><canvas id="c"></canvas>
  <div id="bar"><button id="bFit">Fit</button><button id="bLayers" title="Line modules up left to right: modules that use others first, foundations last">Layers</button><button id="bFocus" title="With a type selected, show only it and its direct neighbours">Focus</button><button id="bSave">Save image</button></div>
  <div id="tip"></div><div id="hint">drag to move · scroll to zoom · click a type · Esc to clear</div></div>
<aside id="right"><div id="detail"></div></aside>
</div>
<script id="data" type="application/json">__DATA__</script>
<script>
(function(){
const D=JSON.parse(document.getElementById('data').textContent);
const N=D.nodes,E=D.edges;
const PAL=['#58a6ff','#ff9f43','#3ecf8e','#c77dff','#ffd166','#ef476f','#06d6a0','#8d99ae'];
const STRUCT=new Set(['propertyType','parameterType','returnType','initializerDependency']);
const mods=[...new Set(N.map(n=>n.module))].sort();
const mcol=m=>PAL[mods.indexOf(m)%PAL.length];
const hidden=new Set();let structuralOnly=false,layered=false,focusMode=false;
N.forEach((n,i)=>{n.i=i;n.out=[];n.inn=[];n.x=0;n.y=0;n.vx=0;n.vy=0});
E.forEach((e,i)=>{e.i=i;N[e.s].out.push(e);N[e.t].inn.push(e)});
N.forEach(n=>{n.deg=n.out.length+n.inn.length;n.r=4+Math.min(12,Math.sqrt(n.deg)*1.4)});
// only the most connected types are named when zoomed out, or a large map is all text
const labelDeg=Math.max(12,N.map(n=>n.deg).sort((a,b)=>b-a)[40]||0);
// module centres: a circle, or a left-to-right line in Layers view
const cen={};
const flowCount={};E.forEach(e=>{const a=N[e.s].module,b=N[e.t].module;if(a!==b){flowCount[a+'\u2192'+b]=(flowCount[a+'\u2192'+b]||0)+1}});
function layerOrder(){const sc={};mods.forEach(m=>sc[m]=0);for(const k in flowCount){const [a,b]=k.split('\u2192');sc[a]+=flowCount[k];sc[b]-=flowCount[k]}return [...mods].sort((a,b)=>sc[b]-sc[a]||a.localeCompare(b))}
function placeCentres(){
 if(layered){const o=layerOrder(),gap=Math.max(300,Math.min(420,1500/Math.max(o.length,1)));
  // wide enough for the types each module holds
  const rad=o.map(m=>Math.sqrt(N.filter(n=>n.module===m).length)*17),xs=[0];for(let k=1;k<o.length;k++)xs[k]=xs[k-1]+Math.max(gap,rad[k-1]+rad[k]+80);
  const mid=(xs[xs.length-1]||0)/2;o.forEach((m,k)=>{cen[m]={x:xs[k]-mid,y:0}})}
 else{const R0=Math.max(150,mods.length*55,Math.sqrt(N.length)*16);mods.forEach((m,k)=>{const a=k/mods.length*Math.PI*2-Math.PI/2;cen[m]={x:Math.cos(a)*R0,y:Math.sin(a)*R0}})}}
placeCentres();
N.forEach((n,i)=>{const c=cen[n.module];n.x=c.x+Math.cos(i*2.4)*60;n.y=c.y+Math.sin(i*2.4)*60});
document.getElementById('pname').textContent=D.name;
document.getElementById('psub').textContent=N.length+' types \u00b7 '+E.length+' links \u00b7 '+D.platform;
function esc(s){return String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))}
// module chips
const modsEl=document.getElementById('mods');
mods.forEach(m=>{const c=N.filter(n=>n.module===m).length;const d=document.createElement('div');d.className='chip';
 d.innerHTML='<span class="dot" style="background:'+mcol(m)+'"></span><span>'+esc(m)+'</span><span class="n">'+c+'</span>';
 d.onclick=()=>{hidden.has(m)?hidden.delete(m):hidden.add(m);d.classList.toggle('off',hidden.has(m));if(sel&&!visible(sel))select(null);alpha=.3;draw()};modsEl.appendChild(d)});
// module flow
const fe=Object.entries(flowCount).sort((a,b)=>b[1]-a[1]);
document.getElementById('flow').innerHTML=fe.length?fe.slice(0,10).map(([k,v])=>'<div class="flow"><span>'+esc(k.replace('\u2192',' \u2192 '))+'</span><b>'+v+'</b></div>').join(''):'<div class="sub">No links cross modules.</div>';
const visible=n=>!hidden.has(n.module);
const edgeOn=e=>visible(N[e.s])&&visible(N[e.t])&&(!structuralOnly||STRUCT.has(e.kind));
document.getElementById('structural').onchange=ev=>{structuralOnly=ev.target.checked;if(sel)select(sel.i);alpha=.3;draw()};
// "Start here": the composition root, then the most depended-on types
(function(){const users=N.map(n=>new Set(n.inn.map(e=>e.s)).size);
 const top=N.filter(n=>n.i!==D.root).sort((a,b)=>users[b.i]-users[a.i]).slice(0,5);
 const items=[];if(D.root!=null)items.push([N[D.root],'composition root']);
 top.forEach(n=>items.push([n,'used by '+users[n.i]]));
 const ul=document.getElementById('start');
 ul.innerHTML=items.map(([n,t])=>'<li data-i="'+n.i+'"><span class="dot" style="background:'+mcol(n.module)+'"></span><span>'+esc(n.id)+'</span><span class="k">'+esc(t)+'</span></li>').join('');
 ul.querySelectorAll('li').forEach(li=>li.onclick=()=>{const n=N[+li.dataset.i];select(n.i);focus(n)})})();
// canvas
const cv=document.getElementById('c'),ctx=cv.getContext('2d');let W=0,H=0,dpr=1;
const T={k:1,x:0,y:0};
function resize(){const r=cv.parentElement.getBoundingClientRect();dpr=window.devicePixelRatio||1;W=r.width;H=r.height;cv.width=W*dpr;cv.height=H*dpr;if(!T.set){T.x=W/2;T.y=H/2;T.set=true}draw()}
window.addEventListener('resize',resize);
function fit(){const vs=N.filter(shown);if(!vs.length)return;let x0=1e9,y0=1e9,x1=-1e9,y1=-1e9;
 for(const n of vs){x0=Math.min(x0,n.x-n.r-30);x1=Math.max(x1,n.x+n.r+30);y0=Math.min(y0,n.y-n.r-40);y1=Math.max(y1,n.y+n.r+30)}
 const k=Math.min(2.5,Math.max(.02,Math.min(W/(x1-x0),H/(y1-y0))));T.k=k;T.x=W/2-(x0+x1)/2*k;T.y=H/2-(y0+y1)/2*k;draw()}
// layout
let alpha=1,fitWhenSettled=false;
function step(){
 const vs=N.filter(visible);
 for(let a=0;a<vs.length;a++){const p=vs[a];
  for(let b=a+1;b<vs.length;b++){const q=vs[b];let dx=p.x-q.x,dy=p.y-q.y,d2=dx*dx+dy*dy+.01;if(d2>90000)continue;const f=1800/d2,d=Math.sqrt(d2);dx/=d;dy/=d;p.vx+=dx*f;p.vy+=dy*f;q.vx-=dx*f;q.vy-=dy*f}
  const c=cen[p.module];p.vx+=(c.x-p.x)*.014;p.vy+=(c.y-p.y)*.014}
 for(const e of E){if(!edgeOn(e))continue;const p=N[e.s],q=N[e.t];let dx=q.x-p.x,dy=q.y-p.y,d=Math.sqrt(dx*dx+dy*dy)+.01;// a type with hundreds of links would otherwise overshoot further every step
  // in Layers, links between modules pull less, so the columns stay apart
  const f=(d-70)*Math.min(.008,.12/Math.max(p.deg,q.deg))*(layered&&p.module!==q.module?.1:1);dx/=d;dy/=d;p.vx+=dx*f;p.vy+=dy*f;q.vx-=dx*f;q.vy-=dy*f}
 for(const n of vs){if(n===drag)continue;n.vx*=.82;n.vy*=.82;const v=Math.hypot(n.vx,n.vy);if(v>40){n.vx*=40/v;n.vy*=40/v}n.x+=n.vx*alpha;n.y+=n.vy*alpha}
 alpha*=.985;
}
// selection
let sel=null,hov=null,deps=new Set(),users=new Set(),reach=new Set();
function shown(n){return visible(n)&&(!focusMode||!sel||n===sel||deps.has(n.i)||users.has(n.i))}
function bfs(start,dir){const seen=new Set([start.i]),q=[start];while(q.length){const n=q.shift();for(const e of (dir==='in'?n.inn:n.out)){if(!edgeOn(e))continue;const m=N[dir==='in'?e.s:e.t];if(!seen.has(m.i)&&visible(m)){seen.add(m.i);q.push(m)}}}seen.delete(start.i);return seen}
function select(i){sel=i==null?null:N[i];deps=new Set();users=new Set();reach=new Set();
 if(sel){for(const e of sel.out)if(edgeOn(e))deps.add(e.t);for(const e of sel.inn)if(edgeOn(e))users.add(e.s);reach=bfs(sel,'in')}
 detail();draw()}
function row(n,kind,loc){return '<li data-i="'+n.i+'" title="'+esc(loc||'')+'"><span class="dot" style="background:'+mcol(n.module)+'"></span><span>'+esc(n.id)+'</span><span class="k">'+esc(kind||'')+'</span></li>'}
function detail(){const el=document.getElementById('detail');
 if(!sel){el.innerHTML='<div class="empty"><b>Click a type</b> to see what it depends on, what uses it, and what a change to it could reach.<br><br>New here? Pick one from <b>Start here</b> on the left. Press <b>Layers</b> to see which modules sit on top of which.</div>';return}
 const outs=sel.out.filter(edgeOn),ins=sel.inn.filter(edgeOn);
 const uniq=(arr,f)=>{const m=new Map();arr.forEach(e=>{const k=f(e);if(!m.has(k))m.set(k,e)});return [...m.values()]};
 const od=uniq(outs,e=>e.t),id=uniq(ins,e=>e.s);
 el.innerHTML='<div class="title">'+esc(sel.id)+'</div>'
 +'<span class="badge" style="color:'+mcol(sel.module)+'">'+esc(sel.module)+'</span><span class="badge">'+esc(sel.kind)+'</span>'+(sel.role?'<span class="badge">'+esc(sel.role)+'</span>':'')
 +'<div class="loc" style="margin-top:8px">'+esc(sel.path)+':'+sel.line+'</div>'
 +'<div class="reach"><b>'+reach.size+'</b> type'+(reach.size===1?'':'s')+' could be affected by a change here<div class="sub">everything that names it, directly or through other types. Users of a protocol it conforms to are not counted; keel impact lists those.</div></div>'
 +'<h2>Depends on ('+od.length+')</h2><ul class="list">'+(od.map(e=>row(N[e.t],e.kind,e.file+':'+e.line)).join('')||'<li class="sub">Nothing in this project.</li>')+'</ul>'
 +'<h2>Used by ('+id.length+')</h2><ul class="list">'+(id.map(e=>row(N[e.s],e.kind,e.file+':'+e.line)).join('')||'<li class="sub">Nothing uses it.</li>')+'</ul>';
 el.querySelectorAll('li[data-i]').forEach(li=>li.onclick=()=>{const i=+li.dataset.i;select(i);focus(N[i])})}
function focus(n){T.x=W/2-n.x*T.k;T.y=H/2-n.y*T.k;draw()}
// drawing helpers
function hull(pts){pts.sort((a,b)=>a[0]-b[0]||a[1]-b[1]);const cr=(o,a,b)=>(a[0]-o[0])*(b[1]-o[1])-(a[1]-o[1])*(b[0]-o[0]);
 const lo=[];for(const p of pts){while(lo.length>1&&cr(lo[lo.length-2],lo[lo.length-1],p)<=0)lo.pop();lo.push(p)}
 const up=[];for(let i=pts.length-1;i>=0;i--){const p=pts[i];while(up.length>1&&cr(up[up.length-2],up[up.length-1],p)<=0)up.pop();up.push(p)}
 lo.pop();up.pop();return lo.concat(up)}
function arrow(p,t,col){const dx=t.x-p.x,dy=t.y-p.y,d=Math.hypot(dx,dy);if(d<t.r*2+6)return;const ux=dx/d,uy=dy/d,s=7/T.k,bx=t.x-ux*(t.r+2/T.k),by=t.y-uy*(t.r+2/T.k);
 ctx.fillStyle=col;ctx.beginPath();ctx.moveTo(bx,by);ctx.lineTo(bx-ux*s-uy*s*.5,by-uy*s+ux*s*.5);ctx.lineTo(bx-ux*s+uy*s*.5,by-uy*s-ux*s*.5);ctx.closePath();ctx.fill()}
function shape(n){const r=n.r;ctx.beginPath();
 if(n.role==='persistence'){ctx.moveTo(n.x,n.y-r*1.25);ctx.lineTo(n.x+r*1.25,n.y);ctx.lineTo(n.x,n.y+r*1.25);ctx.lineTo(n.x-r*1.25,n.y);ctx.closePath()}
 else if(n.role==='coordinator'){ctx.rect(n.x-r,n.y-r,r*2,r*2)}
 else ctx.arc(n.x,n.y,r,0,7)}
function draw(){
 ctx.setTransform(dpr,0,0,dpr,0,0);ctx.clearRect(0,0,W,H);ctx.save();ctx.translate(T.x,T.y);ctx.scale(T.k,T.k);
 const hasSel=!!sel,q=document.getElementById('q').value.trim().toLowerCase();
 // module outlines + names
 ctx.lineJoin='round';
 for(const m of mods){if(hidden.has(m))continue;const pts=[];for(const n of N){if(n.module!==m||!shown(n))continue;const pd=n.r+16;pts.push([n.x-pd,n.y-pd],[n.x+pd,n.y-pd],[n.x+pd,n.y+pd],[n.x-pd,n.y+pd])}
  if(!pts.length)continue;const h=hull(pts);ctx.beginPath();h.forEach((p,i)=>i?ctx.lineTo(p[0],p[1]):ctx.moveTo(p[0],p[1]));ctx.closePath();
  ctx.globalAlpha=hasSel?.05:.08;ctx.fillStyle=mcol(m);ctx.fill();ctx.globalAlpha=hasSel?.18:.35;ctx.strokeStyle=mcol(m);ctx.lineWidth=1.2/T.k;ctx.stroke();
  let top=1e9,cx=0;for(const p of h){if(p[1]<top)top=p[1];cx+=p[0]}cx/=h.length;
  ctx.globalAlpha=hasSel?.5:.9;ctx.fillStyle=mcol(m);ctx.font='600 '+(14/T.k)+'px -apple-system,system-ui,sans-serif';ctx.textAlign='center';ctx.textBaseline='bottom';ctx.fillText(m,cx,top-4/T.k);ctx.globalAlpha=1}
 ctx.textAlign='left';
 // edges
 for(const e of E){if(!edgeOn(e)||!shown(N[e.s])||!shown(N[e.t]))continue;const p=N[e.s],t=N[e.t];let col='#ffffff12',w=.7;
  if(hasSel){if(e.s===sel.i){col='#58a6ffcc';w=1.6}else if(e.t===sel.i){col='#ff9f43cc';w=1.6}else if(reach.has(e.s)&&(reach.has(e.t)||e.t===sel.i)){col='#ffd16655';w=1}else col='#ffffff06'}
  ctx.strokeStyle=col;ctx.lineWidth=w/T.k;ctx.beginPath();ctx.moveTo(p.x,p.y);ctx.lineTo(t.x,t.y);ctx.stroke();
  if(hasSel&&w>1.5)arrow(p,t,col)}
 // nodes
 for(const n of N){if(!shown(n))continue;let a=1,ring=null;
  if(hasSel){if(n===sel)ring='#fff';else if(deps.has(n.i))ring='#58a6ff';else if(users.has(n.i))ring='#ff9f43';else if(reach.has(n.i))ring='#ffd166';else a=.18}
  else if(q&&!n.id.toLowerCase().includes(q))a=.15;
  ctx.globalAlpha=a;ctx.fillStyle=mcol(n.module);shape(n);ctx.fill();
  if(ring||n===hov){ctx.strokeStyle=ring||'#fff';ctx.lineWidth=2/T.k;ctx.stroke()}ctx.globalAlpha=1}
 // labels
 ctx.font=(11/T.k)+'px -apple-system,system-ui,sans-serif';ctx.textBaseline='middle';
 for(const n of N){if(!shown(n))continue;const show=n===sel||n===hov||(hasSel&&(deps.has(n.i)||users.has(n.i)))||(!hasSel&&(T.k>1.6||n.deg>labelDeg))||(q&&n.id.toLowerCase().includes(q));
  if(!show)continue;ctx.fillStyle='#e6edf3';ctx.globalAlpha=hasSel&&!(n===sel||deps.has(n.i)||users.has(n.i))?.3:1;ctx.fillText(n.id,n.x+n.r+3/T.k,n.y);ctx.globalAlpha=1}
 ctx.restore()}
// interaction
function world(ev){const r=cv.getBoundingClientRect();return {x:(ev.clientX-r.left-T.x)/T.k,y:(ev.clientY-r.top-T.y)/T.k}}
function hit(w){let best=null,bd=1e9;for(const n of N){if(!shown(n))continue;const d=Math.hypot(n.x-w.x,n.y-w.y);if(d<n.r+4/T.k&&d<bd){bd=d;best=n}}return best}
let drag=null,pan=null,moved=false;
cv.onmousedown=ev=>{const w=world(ev);const n=hit(w);moved=false;if(n){drag=n}else{pan={x:ev.clientX-T.x,y:ev.clientY-T.y}}cv.classList.add('drag')};
window.onmouseup=ev=>{if(drag&&!moved)select(drag.i);else if(pan&&!moved&&!hit(world(ev)))select(null);drag=null;pan=null;cv.classList.remove('drag')};
cv.onmousemove=ev=>{const tip=document.getElementById('tip');
 if(drag){const w=world(ev);drag.x=w.x;drag.y=w.y;drag.vx=drag.vy=0;moved=true;alpha=Math.max(alpha,.25);return}
 if(pan){T.x=ev.clientX-pan.x;T.y=ev.clientY-pan.y;moved=true;draw();return}
 const n=hit(world(ev));if(n!==hov){hov=n;draw()}
 if(n){const r=cv.getBoundingClientRect();tip.style.display='block';tip.style.left=(ev.clientX-r.left+12)+'px';tip.style.top=(ev.clientY-r.top+12)+'px';tip.innerHTML='<b>'+esc(n.id)+'</b><br><span style="color:#8b949e">'+esc(n.module)+' \u00b7 '+esc(n.role||n.kind)+' \u00b7 '+n.deg+' links</span>'}else tip.style.display='none'};
cv.onwheel=ev=>{ev.preventDefault();const r=cv.getBoundingClientRect(),mx=ev.clientX-r.left,my=ev.clientY-r.top;const k=Math.min(6,Math.max(.02,T.k*(ev.deltaY<0?1.12:1/1.12)));T.x=mx-(mx-T.x)*(k/T.k);T.y=my-(my-T.y)*(k/T.k);T.k=k;draw()};
const qi=document.getElementById('q');
qi.oninput=()=>draw();
qi.onkeydown=ev=>{if(ev.key==='Enter'){const t=qi.value.trim().toLowerCase();if(!t)return;const m=N.filter(n=>visible(n)&&n.id.toLowerCase().includes(t)).sort((a,b)=>(a.id.toLowerCase()!==t)-(b.id.toLowerCase()!==t)||b.deg-a.deg)[0];if(m){select(m.i);focus(m)}}};
document.addEventListener('keydown',ev=>{if(ev.key==='Escape'){qi.value='';select(null)}});
// toolbar
const bL=document.getElementById('bLayers'),bF=document.getElementById('bFocus');
document.getElementById('bFit').onclick=fit;
bL.onclick=()=>{layered=!layered;bL.classList.toggle('on',layered);placeCentres();alpha=1;fitWhenSettled=true;document.getElementById('hint').textContent=layered?'Layers: modules that use others on the left, foundations on the right':'drag to move \u00b7 scroll to zoom \u00b7 click a type \u00b7 Esc to clear'};
bF.onclick=()=>{focusMode=!focusMode;bF.classList.toggle('on',focusMode);draw();if(focusMode&&sel)fit()};
document.getElementById('bSave').onclick=()=>{cv.toBlob(b=>{if(!b)return;const a=document.createElement('a');a.href=URL.createObjectURL(b);a.download=(D.name||'architecture')+'-map.png';a.click();setTimeout(()=>URL.revokeObjectURL(a.href),2000)})};
function loop(){if(alpha>.005){step();draw()}else if(fitWhenSettled){fitWhenSettled=false;fit()}requestAnimationFrame(loop)}
detail();resize();for(let i=0,n=N.length>800?40:300;i<n;i++)step();alpha=.3;fit();loop();
})();
</script></body></html>
