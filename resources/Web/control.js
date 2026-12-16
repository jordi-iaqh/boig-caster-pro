'use strict';
const el=id=>document.getElementById(id);
let key=location.hash.slice(1)||sessionStorage.getItem('access')||'', titles=[], busy=false;
if(location.hash) history.replaceState(null,'','/');
async function api(path,cmd){
 const r=await fetch('/api/'+path,{method:cmd?'POST':'GET',headers:{Authorization:'Bearer '+key,...(cmd?{'Content-Type':'application/json'}:{})},body:cmd?JSON.stringify(cmd):undefined,cache:'no-store'});
 if(r.status===401){el('desk').hidden=true;el('login').hidden=false;throw Error('Abre el enlace que muestra la mesa o introduce su clave.');}
 if(!r.ok)throw Error('La mesa no ha aceptado el cambio.');return r.json();
}
async function send(cmd){try{await api('action',cmd);await refresh();}catch(e){el('status').textContent=e.message;}}
function buttons(id,items){const box=el(id);box.replaceChildren();for(const [text,cmd,style] of items){const b=document.createElement('button');b.textContent=text;b.className=style||'';b.onclick=()=>send(cmd);box.append(b);}}
async function refresh(){
 if(busy)return;busy=true;
 try{const s=await api('state');sessionStorage.setItem('access',key);el('desk').hidden=false;el('login').hidden=true;
 el('status').textContent='Conectado · '+(s.record?'REC activo':'REC parado')+' · '+(s.iso?'MultiCorder activo':'MultiCorder parado');
 const name=n=>s.inputs.find(i=>i.number===n)?.name||'Sin entrada';el('pv').textContent=name(s.preview);el('pg').textContent=name(s.program);
 const sig=JSON.stringify(s);
 if(el('desk').dataset.last!==sig){
  buttons('inputs',s.inputs.map(i=>[i.number+' · '+i.name,{preview:i.number},i.number===s.preview?'selected':i.number===s.program?'on':'']));
  buttons('actions',s.actions.filter(x=>!x.startsWith('Overlay ')).map(x=>[x,{action:x},x==='FTB'&&s.black||x==='Record'&&s.record||x==='MultiCorder'&&s.iso?'on':'']));
  buttons('layers',s.actions.filter(x=>x.startsWith('Overlay ')).map(x=>[x,{action:x},s.overlays.includes(x)?'on':'']));
  const ts=s.inputs.filter(i=>typeof i.text==='string'),sel=el('titles'),prev=sel.value;
  if(JSON.stringify(ts)!==JSON.stringify(titles)){titles=ts;sel.replaceChildren(...ts.map(i=>new Option(i.name,i.number)));if(ts.some(i=>String(i.number)===prev))sel.value=prev;if(document.activeElement!==el('caption'))sel.onchange();}
  el('titleBox').hidden=!ts.length;el('desk').dataset.last=sig;
 }
 }catch(e){el('status').textContent=e.message;}finally{busy=false;}
}
el('titles').onchange=()=>el('caption').value=titles.find(i=>String(i.number)===el('titles').value)?.text||'';
el('save').onclick=()=>send({title:Number(el('titles').value),text:el('caption').value});
el('login').onsubmit=e=>{e.preventDefault();key=el('key').value.trim();refresh();};
refresh();setInterval(refresh,1000);
