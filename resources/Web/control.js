'use strict';
// Página para tablet, móvil u otro ordenador: guion, Program y mando. Solo habla con la mesa, sin servicios externos.
const el=id=>document.getElementById(id);
const store={get(k){try{return localStorage.getItem(k);}catch{return null;}},set(k,v){try{localStorage.setItem(k,v);}catch{}}};
const remoteEnglish=(store.get('bcRemoteLang')||navigator.language||'es').slice(0,2).toLowerCase()!=='es';
const translations={
 "Guion": "Script",
 "Mando": "Controls",
 "Conectando…": "Connecting…",
 "Sin conexión con Boig Caster Pro. Reintentando…": "Disconnected from Boig Caster Pro. Retrying…",
 "En el Mac, abre Paneles → Tablet, móvil u otro ordenador. Escanea uno de los códigos QR o escribe aquí sus 6 cifras.": "On your Mac, open Panels → Tablet, Phone or Another Computer. Scan a QR code or enter its six digits here.",
 "Código": "Code",
 "Conectar": "Connect",
 "Esperando la imagen del Program…": "Waiting for Program video…",
 "Imagen del Program": "Program video",
 "▶ Iniciar": "▶ Start",
 "Subir una línea": "Up one line",
 "Bajar una línea": "Down one line",
 "Al inicio": "Restart",
 "Letra más pequeña": "Smaller text",
 "Letra más grande": "Larger text",
 "Espejo": "Mirror",
 "Pantalla completa": "Full screen",
 "Enlace caducado": "Link expired",
 "La mesa no ha aceptado el cambio.": "The switcher did not accept the change.",
 "No ha llegado a la mesa. Vuelve a intentarlo.": "Could not reach the switcher. Try again.",
 "❚❚ Pausar": "❚❚ Pause",
 "Tocar = preparar en Preview": "Tap to preview",
 "Tocar = directo al Program": "Tap to take live",
 "Tomas": "Shots",
 "No hay entradas en la mesa.": "No inputs available.",
 "Pasar a Program": "Take to Program",
 "Toca otra vez para parar": "Tap again to stop",
 "■ Parar ": "■ Stop ",
 "Grabar": "Record",
 "◀ Anterior": "◀ Previous",
 "Siguiente ▶": "Next ▶",
 "Micrófonos y audio": "Microphones and audio",
 "Muteado · ": "Muted · ",
 "Más: overlays, efectos y títulos": "More: overlays, effects and titles",
 "Otras acciones": "Other actions",
 "Editar título": "Edit title",
 "Aplicar título": "Apply title",
 "Conectado": "Connected",
 "Conectado · solo ver": "Connected · view only",
 "Demasiados intentos. Espera un minuto y mira el código nuevo en el Mac.": "Too many attempts. Wait a minute and check the new code on your Mac.",
 "Ese código no vale. Comprueba que el panel sigue abierto en el Mac.": "Invalid code. Check that the panel is still open on your Mac.",
 "No llego a la mesa. ¿Estás en la misma wifi?": "Could not reach the switcher. Are you on the same Wi-Fi network?",
 "No se ha podido entrar. Revisa el código.": "Could not connect. Check the code.",
 "Diapositiva": "Slide",
 "de": "of"
};
const ui=text=>remoteEnglish?(translations[text]||text):text;
if(remoteEnglish){
 document.documentElement.lang='en';
 for(const node of document.querySelectorAll('button,label,p,[aria-label]')){
  if(node.hasAttribute('aria-label'))node.setAttribute('aria-label',ui(node.getAttribute('aria-label')));
  for(const child of node.childNodes)if(child.nodeType===3)child.data=child.data.replace(/\S.*\S|\S/,text=>ui(text));
 }
}
for(const parent of [el('login'),el('top')]){
 const lang=document.createElement('button');lang.type='button';lang.textContent=remoteEnglish?'ES':'EN';
 lang.setAttribute('aria-label',remoteEnglish?'Español':'English');
 lang.onclick=()=>{store.set('bcRemoteLang',remoteEnglish?'es':'en');location.reload()};parent.append(lang);
}
const sess={get(){try{return sessionStorage.getItem('access');}catch{return null;}},set(v){try{sessionStorage.setItem('access',v);}catch{}}};
let key=location.hash.slice(1)||sess.get()||'', ready=false, control=false, state=null, failures=0;
if(location.hash){sess.set(key);history.replaceState(null,'','/');}
// Enlace nuevo pegado en la misma pestaña: sin recargar, el navegador no lo leería.
addEventListener('hashchange',()=>{if(location.hash.length>1)location.reload();});
const sleep=ms=>new Promise(r=>setTimeout(r,ms));
class Denied extends Error{}

async function request(path,cmd){
 const stop=new AbortController(), timer=setTimeout(()=>stop.abort(),5000);
 try{
  const r=await fetch('/api/'+path,{method:cmd?'POST':'GET',signal:stop.signal,cache:'no-store',headers:{Authorization:'Bearer '+key,...(cmd?{'Content-Type':'application/json'}:{})},body:cmd?JSON.stringify(cmd):undefined});
  if(r.status===401){ready=false;el('desk').hidden=el('top').hidden=true;el('lost').hidden=true;el('login').hidden=false;throw new Denied(ui('Enlace caducado'));}
  return {r,body:r.status===200?(path.startsWith('frame')?await r.blob():await r.json()):null};
 }finally{clearTimeout(timer);}
}
function say(t){el('status').textContent=t;}
let sayUntil=0;
async function send(cmd){
 try{const {r}=await request('action',cmd);if(r.status!==200){say(ui('La mesa no ha aceptado el cambio.'));sayUntil=Date.now()+3000;}await refresh();}
 catch(e){if(!(e instanceof Denied)){say(ui('No ha llegado a la mesa. Vuelve a intentarlo.'));sayUntil=Date.now()+3000;}}
}

// ---- Paneles visibles
const panels=['script','program','controls'];
let shown;try{shown=JSON.parse(store.get('panels'));}catch{}
if(!Array.isArray(shown)||!shown.length)shown=panels.slice();
let single=store.get('single')||'script';
const small=matchMedia('(max-width:699px),(max-height:480px)');
const visible=p=>(p!=='controls'||control)&&(small.matches?p===(single==='controls'&&!control?'script':single):shown.includes(p));
function layout(){
 const d=el('desk');if(!control&&!small.matches&&!shown.some(p=>p!=='controls'))shown=['script','program'];
 for(const p of panels){el(p).hidden=!visible(p);d.classList.toggle('no'+p,!visible(p));}
 d.classList.toggle('solo',panels.filter(visible).length===1);
 for(const b of el('tabs').children){b.hidden=b.dataset.panel==='controls'&&!control;b.setAttribute('aria-pressed',visible(b.dataset.panel));}
 el('transport').hidden=!control;measure();
}
el('tabs').onclick=e=>{const p=e.target.dataset.panel;if(!p)return;
 if(small.matches){single=p;store.set('single',p);}
 else{const next=shown.includes(p)?shown.filter(x=>x!==p):[...shown,p];if(next.some(x=>x!=='controls'||control)){shown=next;store.set('panels',JSON.stringify(shown));}}
 layout();};
small.addEventListener('change',layout);

// ---- Guion: la mesa manda la posición como carácter; aquí se convierte a la altura de esa línea en esta pantalla.
let script={rev:-1,text:'',style:{}}, words=[], lines=[], samples=[], unit=1, lh=1, guide=0;
let scale=Math.min(2.5,Math.max(.4,Number(store.get('scale'))||1));
const clamp=(v,a,b)=>Math.min(b,Math.max(a,v));
const colour=(c,d)=>/^#[0-9a-f]{6,8}$/i.test(c||'')?c:d;
function buildText(){
 const box=el('text');box.replaceChildren();words=[];let at=0;
 for(const para of script.text.split('\n')){
  const div=document.createElement('div');let last=0;const spans=[];
  for(const m of para.matchAll(/\[\s*(?:DIAPO(?:SITIVA)?|SLIDE)\s*(?:\d+|\+|-|SIGUIENTE|ANTERIOR)?\s*\]|\S+/gi)){
   if(m.index>last)div.append(para.slice(last,m.index));
   const s=document.createElement('span');s.textContent=m[0];if(/^\[\s*(DIAPO|SLIDE)/i.test(m[0])&&m[0].endsWith(']'))s.className='mark';
   div.append(s);spans.push([at+m.index,s]);last=m.index+m[0].length;
  }
  box.append(div);words.push({start:at,div,spans});at+=para.length+1;
 }
}
function measure(){
 const st=script.style, W=el('stage').clientWidth, H=el('stage').clientHeight;if(!W||!H)return;
 unit=W/1000;const size=clamp(st.size||64,16,220)*unit*scale, bg=colour(st.bg,'#000000'), mark=colour(st.mark,'#ffc21a');
 lh=size*1.17*Math.max(1,st.spacing||1.25);guide=H*clamp(st.guide||.33,.08,.8);
 const box=el('text'), m=W*clamp(st.margin??.08,0,.3);
 Object.assign(box.style,{width:W+'px',padding:`0 ${m}px`,fontFamily:`"${String(st.font||'').replace(/["\\]/g,'')}","Helvetica Neue",Roboto,Arial,sans-serif`,fontSize:size+'px',fontWeight:st.bold?700:400,lineHeight:lh+'px',color:colour(st.fg,'#ffffff'),textAlign:st.align==1?'center':'left'});
 el('stage').style.background=bg;box.style.setProperty('--mark',mark);
 for(const s of box.querySelectorAll('.mark'))s.style.color=mark;
 for(const p of words){p.div.style.minHeight=lh+'px';p.div.style.marginBottom=size*.45+'px';}
 lines=[];
 for(const p of words){const top=p.div.offsetTop;let row=-1;
  for(const [start,s] of p.spans){const k=Math.max(0,Math.round((s.offsetTop+s.offsetHeight/2-lh/2)/lh));if(k>row){lines.push({start:row<0?p.start:start,top:top+k*lh});row=k;}}
  if(row<0)lines.push({start:p.start,top});
 }
 lines.push({start:script.text.length+1,top:box.offsetHeight});
 Object.assign(el('band').style,{top:guide-lh*.62+'px',height:lh*1.24+'px',background:mark});
 Object.assign(el('shade').style,{height:Math.max(1,guide-lh*.62)+'px',background:st.dimRead?`linear-gradient(to top,${bg.slice(0,7)}40,${bg.slice(0,7)}c7)`:'none'});
 const a=lh*.32,w=lh*.38;
 Object.assign(el('al').style,{left:'4px',top:guide-a+'px',borderWidth:`${a}px 0 ${a}px ${w}px`,borderLeftColor:mark});
 Object.assign(el('ar').style,{right:'4px',top:guide-a+'px',borderWidth:`${a}px ${w}px ${a}px 0`,borderRightColor:mark});
}
function heightOf(pos){
 let a=0,b=lines.length-2;if(b<0)return 0;
 while(a<b){const c=(a+b+1)>>1;if(lines[c].start<=pos)a=c;else b=c-1;}
 const l=lines[a],n=lines[a+1];return l.top+(n.top-l.top)*clamp((pos-l.start)/Math.max(1,n.start-l.start),0,1);
}
// Se dibuja con 300 ms de retraso entre dos posiciones conocidas: avance suave aunque la red vaya a tirones.
function draw(){
 requestAnimationFrame(draw);if(!samples.length||!lines.length||el('script').hidden)return;
 const t=performance.now()-300;while(samples.length>2&&samples[1].t<=t)samples.shift();
 const a=samples[0],b=samples[1];let y=heightOf(a.pos);
 if(b){const f=clamp((t-a.t)/Math.max(1,b.t-a.t),0,1);y+=(heightOf(b.pos)-y)*f;}
 el('text').style.transform=`translate3d(0,${(guide-y).toFixed(2)}px,0)`;
}
async function followScript(){
 for(;;){
  if(!ready||document.hidden||el('script').hidden){await sleep(250);continue;}
  const began=performance.now();
  try{
   const {body:p}=await request('prompter?n='+script.rev);
   if(p){
    if(p.text!==undefined){const changed=p.text!==script.text;script={rev:p.rev,text:p.text,style:p.style||{}};if(changed||!words.length)buildText();samples=[];measure();}
    samples.push({t:performance.now(),pos:p.pos});if(samples.length>40)samples.shift();
    el('clock').textContent=p.clock;el('play').textContent=p.playing?ui('❚❚ Pausar'):ui('▶ Iniciar');
   }
  }catch{await sleep(400);}
  await sleep(Math.max(20,120-(performance.now()-began)));
 }
}
new ResizeObserver(measure).observe(el('stage'));
function zoom(f){scale=clamp(scale*f,.4,2.5);store.set('scale',scale);measure();}
el('smaller').onclick=()=>zoom(1/1.1);el('bigger').onclick=()=>zoom(1.1);
function flip(on){el('mirror').classList.toggle('flip',on);el('flip').setAttribute('aria-pressed',on);el('flip').classList.toggle('on',on);store.set('flip',on?'1':'');}
el('flip').onclick=()=>flip(!el('mirror').classList.contains('flip'));flip(!!store.get('flip'));
const root=document.documentElement;
if(!root.requestFullscreen&&!root.webkitRequestFullscreen)el('full').hidden=true;
el('full').onclick=()=>{const on=document.fullscreenElement||document.webkitFullscreenElement;
 const r=on?(document.exitFullscreen||document.webkitExitFullscreen).call(document):(root.requestFullscreen||root.webkitRequestFullscreen).call(root);r?.catch?.(()=>{});};
el('transport').onclick=e=>{const p=e.target.dataset.prompter;if(p)send({prompter:p});};

// ---- Program
let seq=0,lastPicture=0;
// Cada fotograma se decodifica aparte y se dibuja ya entero: cambiar el src de una imagen parpadea en negro en Safari.
async function paint(blob){
 let pic,url;
 if(window.createImageBitmap)pic=await createImageBitmap(blob);
 else{pic=new Image();url=URL.createObjectURL(blob);pic.src=url;try{await pic.decode();}finally{URL.revokeObjectURL(url);}}
 const c=el('frame');if(c.width!==pic.width||c.height!==pic.height){c.width=pic.width;c.height=pic.height;}
 c.getContext('2d',{alpha:false}).drawImage(pic,0,0);pic.close?.();
 lastPicture=performance.now();c.hidden=false;el('noimage').hidden=true;
}
async function followProgram(){
 for(;;){
  if(!ready||document.hidden||el('program').hidden){await sleep(250);continue;}
  try{
   const {r,body}=await request('frame?n='+seq);
   if(body){
    seq=Number(r.headers.get('X-Seq'))||0;await paint(body);
   }else{seq=0;img0();await sleep(r.status===204?100:1000);}
  }catch{img0();await sleep(800);}
 }
}
function img0(){if(performance.now()-lastPicture<1500)return;el('frame').hidden=true;el('noimage').hidden=false;}   // nunca dejar una imagen congelada como si fuera el directo

// ---- Mando
let direct=store.get('direct')==='1', armed=0, lastSig='', moreOpen=false;
function button(text,fn,cls){const b=document.createElement('button');b.textContent=text;if(cls)b.className=cls;b.onclick=fn;return b;}
function group(title,items,box){if(!items.length)return;const h=document.createElement('h2');h.textContent=title;const g=document.createElement('div');g.className='grid';g.append(...items);box.append(h,g);}
function renderControls(force){
 const s=state, sig=JSON.stringify([s,direct,armed]);if(!control||!force&&sig===lastSig)return;
 if(document.activeElement?.id==='caption')return;   // no borrar lo que se está escribiendo
 lastSig=sig;const box=el('controls'),scroll=box.scrollTop;box.replaceChildren();
 const seg=document.createElement('div');seg.className='seg';
 const mode=(text,v,cls)=>{const b=button(text,()=>{direct=v;store.set('direct',v?'1':'');renderControls(true);},cls);b.setAttribute('aria-pressed',direct===v);return b;};
 seg.append(mode(ui('Tocar = preparar en Preview'),false),mode(ui('Tocar = directo al Program'),true,'hot'));
 const h=document.createElement('h2');h.textContent=ui('Tomas');box.append(h,seg);
 const g=document.createElement('div');g.className='grid';
 g.append(...s.inputs.map(i=>button(i.number+' · '+i.name,()=>send(direct?{program:i.number}:{preview:i.number}),i.number===s.program?'pg':i.number===s.preview?'pv':'')));
 if(!s.inputs.length)g.append(ui('No hay entradas en la mesa.'));box.append(g);
 group(ui('Pasar a Program'),['Cut','Fade','Merge'].filter(a=>s.actions.includes(a)).map(a=>button(a,()=>send({action:a}))),box);
 const rec=(name,live,label)=>s.actions.includes(name)?[button(live?(armed===name?ui('Toca otra vez para parar'):ui('■ Parar ')+label):'● '+label,()=>{
   if(live&&armed!==name){armed=name;renderControls();setTimeout(()=>{if(armed===name){armed=0;renderControls();}},3000);return;}
   armed=0;send({action:name});},'recbtn'+(live?' live':''))]:[];
 group(ui('Grabar'),[...rec('Record',s.record,'REC'),...rec('MultiCorder',s.iso,'MultiCorder')],box);
 if(s.slides?.total)group(`${ui('Diapositiva')} ${s.slides.n} ${ui('de')} ${s.slides.total}`,[button(ui('◀ Anterior'),()=>send({slide:-1})),button(ui('Siguiente ▶'),()=>send({slide:1}))],box);
 group(ui('Micrófonos y audio'),s.inputs.filter(i=>'muted'in i).map(i=>button((i.muted?ui('Muteado · '):'')+i.name,()=>send({mute:i.number}),i.muted?'mute':'')),box);
 const more=document.createElement('details');more.open=moreOpen;more.ontoggle=()=>moreOpen=more.open;
 const sum=document.createElement('summary');sum.textContent=ui('Más: overlays, efectos y títulos');more.append(sum);
 group('Overlays',s.actions.filter(a=>a.startsWith('Overlay ')).map(a=>button(a,()=>send({action:a}),s.overlays.includes(a)?'on':'')),more);
 group(ui('Otras acciones'),s.actions.filter(a=>!a.startsWith('Overlay ')&&!['Cut','Fade','Merge','Record','MultiCorder'].includes(a)).map(a=>button(a,()=>send({action:a}),a==='FTB'&&s.black?'on':'')),more);
 const ts=s.inputs.filter(i=>typeof i.text==='string');
 if(ts.length){const t=document.createElement('h2');t.textContent=ui('Editar título');const pick=document.createElement('select'),area=document.createElement('textarea');
  pick.append(...ts.map(i=>new Option(i.name,i.number)));area.id='caption';area.rows=2;area.maxLength=2000;
  const load=()=>area.value=ts.find(i=>i.number===Number(pick.value))?.text||'';pick.onchange=load;load();
  more.append(t,pick,area,button(ui('Aplicar título'),()=>{area.blur();send({title:Number(pick.value),text:area.value});}));}
 box.append(more);box.scrollTop=scroll;
}

// ---- Estado
let busy=false;
async function refresh(){
 if(busy)return;busy=true;
 try{
  const {body:s}=await request('state');if(!s)throw Error();
  failures=0;state=s;const first=!ready||control!==s.control;control=s.control;sess.set(key);ready=true;
  el('desk').hidden=el('top').hidden=false;el('login').hidden=true;el('lost').hidden=true;
  if(first)layout();
  el('rec').hidden=!(s.record||s.iso);
  if(Date.now()>sayUntil)say(control?ui('Conectado'):ui('Conectado · solo ver'));
  renderControls();
 }catch(e){if(!(e instanceof Denied)&&++failures>1){el('lost').hidden=false;el('rec').hidden=true;}}
 finally{busy=false;}
}
el('login').onsubmit=async e=>{
 e.preventDefault();const v=el('key').value.trim().replace(/^.*#/,''),digits=v.replace(/\s/g,''),msg=el('loginmsg');msg.textContent='';
 if(/^\d{6}$/.test(digits)){
  try{const r=await fetch('/api/pair',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({code:digits})});
   if(r.status===200)key=(await r.json()).key;
   else{msg.textContent=r.status===429?ui('Demasiados intentos. Espera un minuto y mira el código nuevo en el Mac.'):ui('Ese código no vale. Comprueba que el panel sigue abierto en el Mac.');return;}
  }catch{msg.textContent=ui('No llego a la mesa. ¿Estás en la misma wifi?');return;}
 }else key=v;
 el('key').value='';await refresh();if(!ready)msg.textContent=ui('No se ha podido entrar. Revisa el código.');
};
(async()=>{for(;;){if(key&&!document.hidden&&el('login').hidden)await refresh();else if(!key)el('login').hidden=false;await sleep(600);}})();
followScript();followProgram();draw();
// Mantener la pantalla encendida, si el navegador lo permite en la red local.
const awake=()=>{if(!document.hidden)navigator.wakeLock?.request('screen').catch(()=>{});};
document.addEventListener('visibilitychange',awake);document.addEventListener('click',awake,{once:true});
