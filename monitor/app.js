'use strict';
const el=id=>document.getElementById(id);
const wired=document.body.dataset.wired==='True';
if(wired){
  document.querySelector('h1').textContent='Wired VR';
  el('chartTitle').textContent='SteamVR frame timing';
  el('timingTitle').textContent='PC connections';
  el('plot').setAttribute('aria-label','Mean frame times in milliseconds. Click a sample to inspect.');
  el('keyOnly').nextSibling.textContent='Only device changes, runtime logs and markers';
  document.querySelector('footer').textContent='Windows reports changes across the PC. Direct-mode displays may be hidden. Log events use the time they were read. Frame times are interval averages. Dashes mean no reading was available.';
  const labels=[['cpuMs','CPU'],['gpuMs','GPU'],['compCpu','Compositor CPU'],['compGpu','Compositor GPU']];
  document.querySelectorAll('.legend span').forEach((item,i)=>{
    if(!labels[i])return item.remove();
    item.dataset.series=labels[i][0];
    item.textContent='● '+labels[i][1];
  });
}
const saved=el('recording');
const rows=[], events=[], timing=new Map();
let selected=null, focus=null, lastTime=0, stopping=false, eventCount=-1;
const incidents=[];
function add(parent,tag,text='',cls=''){
  const node=document.createElement(tag);
  node.textContent=text;
  if(cls)node.className=cls;
  parent.append(node);
  return node;
}
function fmt(n,unit='',digits=0){return Number.isFinite(n)?n.toFixed(digits)+unit:'—';}
function ping(ms){return ms===-1?'Timeout':ms===-2?'Error':fmt(ms,' ms');}
const clock=t=>new Date(t).toTimeString().slice(0,8);
function peak(list,key){
  let v=null;
  for(const r of list)if(Number.isFinite(r[key]) && r[key]>=0)v=Math.max(v??0,r[key]);
  return v;
}
function ingest(batch){
  for(const r of batch){
    if(r.t<=lastTime && !r.eventOnly)continue;
    lastTime=r.t;
    if(!r.eventOnly){
      r.hot=r.cpu?.length?Math.max(...r.cpu):null;
      rows.push(r);
    }
    events.push(...r.events);
    for(const e of r.events){
      if(e.kind!=='Frames'||e.missed)incidents.push(e);
    }
    for(const part of r.timing||[]){
      const group=timing.get(part.t)||{};
      for(const k of ['count','spacing','intervals','encode','encoded','decode','decoded'])group[k]=(group[k]||0)+part[k];
      timing.set(part.t,group);
    }
  }
  events.sort((a,b)=>a.t-b.t);
  incidents.sort((a,b)=>a.t-b.t);
}
const metrics=(wired?['CPU frame','GPU frame','Comp. CPU','Comp. GPU','Dropped','Reprojected']:['GPU','Video encoder','VRAM','Upload','Gateway','Headset']).map(label=>{
  const box=add(el('metrics'),'article');
  add(box,'small',label);
  return [add(box,'b'),add(box,'div')];
});
function metric(i,value,sub,warning=false){
  metrics[i][0].textContent=value;
  metrics[i][0].className=warning?'warn':'';
  metrics[i][1].textContent=sub;
}
function currentIndex(){return selected??rows.length-1;}
function nearest(t){
  let lo=0,hi=rows.length-1;
  while(lo<hi){
    const mid=Math.ceil((lo+hi)/2);
    if(rows[mid].t<=t)lo=mid;else hi=mid-1;
  }
  return lo;
}
function inspect(i,event=null){
  selected=i;focus=event;render();
}
function renderEvents(){
  if(eventCount===incidents.length){
    for(const b of el('events').children)b.classList.toggle('selected',b.event===focus);
    return;
  }
  eventCount=incidents.length;
  const panel=el('events'),scroll=panel.scrollTop;
  panel.replaceChildren();
  const list=el('keyOnly').checked?incidents.filter(e=>wired?e.kind!=='Timing':['Mark','Reset','Link'].includes(e.kind)):incidents;
  el('eventCount').textContent=list.length+(list.length===1?' event':' events');
  if(!list.length)add(panel,'p',!wired&&el('keyOnly').checked?'No stream changes or markers.':'No incidents recorded yet.');
  const limit=Number(panel.dataset.limit||100);
  for(let i=list.length-1;i>=Math.max(0,list.length-limit);i--){
    const e=list[i],b=add(panel,'button','','event'+(e===focus?' selected':''));
    b.dataset.kind=e.kind;b.event=e;
    add(b,'time',clock(e.t));
    add(b,'span',e.kind==='Frames'?'Frame report':e.kind);
    add(b,'p',e.text);
    b.onclick=()=>inspect(nearest(e.t),e);
  }
  if(list.length>limit){
    const more=add(panel,'button','Load older events');
    more.onclick=()=>{panel.dataset.limit=limit+100;eventCount=-1;renderEvents();};
  }
  panel.scrollTop=scroll;
}
function lookback(t){
  const pos=nearest(t), slice=[];
  for(let i=pos;i>=0 && rows[i].t>=t-5000;i--)if(rows[i].t<=t)slice.push(rows[i]);
  el('focus').textContent=(focus?focus.kind+' · ':'')+clock(t)+' · 5 s lookback';
  el('note').textContent=(focus?focus.text+' · ':'')+slice.length+' nearby samples. Peaks before this point.';
  const grid=el('window');grid.replaceChildren();
  const fields=wired?[['CPU frame','cpuMs',' ms'],['GPU frame','gpuMs',' ms'],['GPU usage','gpu','%'],['Busiest thread','hot','%'],['Dropped','dropped',''],['Reprojected','reprojected',''],['GPU temperature','temp',' °C'],['VRAM','used',' MiB']]:[['GPU','gpu','%'],['Encoder','encoder','%'],['Busiest thread','hot','%'],['Temperature','temp',' °C'],['Upload','tx',' Mbps'],['Download','rx',' Mbps'],['Gateway','gateway',' ms'],['Headset','headset',' ms']];
  for(const [label,key,unit] of fields){
    const v=peak(slice,key);
    const missed=slice.filter(r=>r[key]===-1).length;
    const cell=add(grid,'div',label);
    add(cell,'b',fmt(v,unit,wired&&unit===' ms'?2:0)+(missed?' · '+missed+' timeout'+(missed>1?'s':''):''));
  }
}
const graph=el('plot'), ctx=graph.getContext('2d');
const axisWidth=38;
const series=document.querySelectorAll('.legend [data-series]');
const palette=getComputedStyle(document.documentElement);
let first=0,last=0;
function plot(index){
  const ratio=window.devicePixelRatio||1;
  const w=graph.clientWidth,h=graph.clientHeight;
  graph.width=w*ratio;graph.height=h*ratio;ctx.scale(ratio,ratio);
  last=Math.min(rows.length-1,index+15);
  first=Math.max(0,last-119);
  const subset=rows.slice(first,last+1);
  const min=rows[first].t,max=rows[last].t;
  const x=t=>axisWidth+(t-min)/Math.max(1000,max-min)*(w-axisWidth-2);
  const top=wired?Math.max(12,...Array.from(series,item=>Math.ceil(peak(subset,item.dataset.series)/4)*4)):
    Math.max(100,Math.ceil(Math.max(peak(subset,'gateway')||0,peak(subset,'headset')||0)/100)*100);
  el('start').textContent=clock(min);el('end').textContent=clock(max);
  el('scale').textContent='0 – '+top+(wired?' ms':' % / ms');
  ctx.lineWidth=1;
  ctx.font='12px Consolas, monospace';
  ctx.textAlign='right';
  for(let i=0;i<=4;i++){
    const y=10+i*(h-20)/4;
    ctx.fillStyle=palette.getPropertyValue('--rule');ctx.fillRect(axisWidth,y,w-axisWidth,1);
    ctx.fillStyle=palette.getPropertyValue('--muted');ctx.fillText(String(top*(4-i)/4),axisWidth-6,y+4);
  }
  for(const e of events){
    if(e.t>=min && e.t<=max && (wired||['Mark','Reset','Ping'].includes(e.kind))){
      ctx.fillStyle=palette.getPropertyValue('--warning');ctx.fillRect(x(e.t),0,2,h);
    }
  }
  for(const item of series){
    const key=item.dataset.series;
    ctx.lineWidth=1.8;ctx.strokeStyle=getComputedStyle(item).color;ctx.beginPath();
    let previous=0;
    for(const r of subset){
      if(!Number.isFinite(r[key])||r[key]<0){previous=0;continue;}
      const px=x(r.t),py=h-10-(h-20)*r[key]/top;
      if(r.t-previous>1700)ctx.moveTo(px,py);else ctx.lineTo(px,py);
      previous=r.t;
    }
    ctx.stroke();
  }
  ctx.fillStyle=palette.getPropertyValue('--ink');ctx.fillRect(x(rows[index].t)-1,0,2,h);
}
function wiredMetrics(r){
  el('logs').textContent=r.runtime+' · '+(r.frames?r.frames+' frames in sample':'No new frames');
  el('advice').hidden=!!r.frames;
  el('advice').textContent='Play through SteamVR for frame timing. PC monitoring continues independently.';
  for(const [i,key] of ['cpuMs','gpuMs','compCpu','compGpu'].entries()){
    metric(i,fmt(r[key],' ms',2),'Sample mean');
  }
  metric(4,fmt(r.dropped),'This sample',r.dropped>0);
  metric(5,fmt(r.reprojected),'This sample',r.reprojected>0);
  el('frameTime').textContent='USB devices '+fmt(r.USB)+' · DisplayPort paths '+fmt(r.DisplayPort);
  el('summary').textContent='Pimax logs '+fmt(r.pimaxLogs)+' · SteamVR logs '+fmt(r.steamLogs)+
    ' · GPU '+fmt(r.gpu,'%')+' · '+fmt(r.temp,' °C',1)+(r.missing?' · '+r.missing+' missing frame records':'');
}
function render(){
  if(!rows.length){
    if(saved)el('clock').textContent='No samples recorded';
    return;
  }
  const i=currentIndex(),r=rows[i],end=rows.at(-1);
  el('clock').textContent=clock(r.t)+(selected===null?'':' · inspecting');
  el('duration').textContent=Math.round((end.t-rows[0].t)/1000)+' s recorded';
  if(!saved&&wired&&Number.isFinite(end.remaining))el('duration').textContent+=' · '+end.remaining+' s left';
  el('resume').hidden=selected===null;
  if(wired)wiredMetrics(r);
  else{
    el('logs').textContent='Steam Link logs · '+end.logs;
    const recent=rows.slice(-5);
    const silent=recent.length>=3 && recent.every(sample=>sample.headset===-1);
    el('advice').hidden=!silent;
    if(silent)el('advice').textContent='No recent headset replies. Check that the headset is awake and its Wi-Fi address still matches. Timeouts alone cannot confirm a Wi-Fi fault.';
    metric(0,fmt(r.gpu,'%'),fmt(r.temp,' °C',1),r.gpu>=95);
    metric(1,fmt(r.encoder,'%'),'GPU 0',r.encoder>=95);
    metric(2,fmt(r.used,' MiB'),r.total?'of '+fmt(r.total,' MiB'):'GPU 0',r.total && r.used/r.total>=.95);
    metric(3,fmt(r.tx,' Mbps',1),'Download '+fmt(r.rx,' Mbps',1));
    for(const [n,k] of [[4,'gateway'],[5,'headset']]){
      const v=r[k];
      metric(n,ping(v),v==null?'Not selected':'Warning at '+r.limit+' ms',v<0||v>=r.limit);
    }
  }
  el('cores').replaceChildren();
  const cpu=r.cpu||[];
  el('cpuAvg').textContent=cpu.length?'Mean '+fmt(cpu.reduce((a,b)=>a+b,0)/cpu.length,'%'):'Unavailable';
  cpu.forEach((v,k)=>{
    const cell=add(el('cores'),'div','','core');
    add(cell,'span','T'+k);cell.append(v+'%');
    const bar=add(cell,'i');bar.style.width=v+'%';if(v>=90)bar.style.background='var(--warning)';
  });
  const at=focus?.t??r.t;
  if(!wired){
    const ft=Math.floor(at/1000)*1000;
    let sampleAt=ft;
    while(sampleAt>ft-5000 && !timing.has(sampleAt))sampleAt-=1000;
    const f=timing.get(sampleAt);
    const avg=(sum,count)=>count?fmt(sum/count/1000,' ms',2):'—';
    el('frameTime').textContent=f?clock(sampleAt)+' · '+f.count+' samples':'No nearby frames';
    const report=events.findLast(e=>e.kind==='Frames' && e.t<=at && e.t>=at-22000);
    el('summary').textContent=(f?'Mean spacing '+avg(f.spacing,f.intervals)+' · Encode '+avg(f.encode,f.encoded)+' · Decode '+avg(f.decode,f.decoded):'Waiting for Steam Link timing records.')+
      (report?' · '+clock(report.t)+' report · '+report.text:' · No nearby display report');
  }
  el('scrub').max=rows.length-1;el('scrub').value=i;
  plot(i);renderEvents();lookback(at);
}
graph.onclick=e=>{
  if(!rows.length)return;
  const fraction=Math.max(0,Math.min(1,(e.offsetX-axisWidth)/(graph.clientWidth-axisWidth-2)));
  inspect(nearest(rows[first].t+fraction*(rows[last].t-rows[first].t)));
};
el('scrub').oninput=e=>inspect(Number(e.target.value));
el('keyOnly').onchange=()=>{eventCount=-1;el('events').scrollTop=0;renderEvents();};
el('resume').onclick=()=>inspect(null);
window.addEventListener('resize',render);
window.addEventListener('themechange',()=>{if(rows.length)plot(currentIndex());});
function state(text,warn=false){el('state').textContent=text;el('state').className=warn?'warn':'';}
async function api(route,post=false){
  const res=await fetch(route,{method:post?'POST':'GET',body:post?'':undefined,cache:'no-store',signal:AbortSignal.timeout(4000)});
  if(!res.ok)throw new Error('Monitor unavailable');
  return res;
}
async function poll(){
  try{
    ingest(await (await api('state')).json());
    if(stopping)return;
    render();state('● Recording');
  }catch{if(!stopping)state('Disconnected · check PowerShell',true);}
  if(!stopping)setTimeout(poll,1000);
}
if(saved){
  ingest(JSON.parse(saved.textContent));state('Saved session');
  document.querySelector('h1').textContent=wired?'Wired VR report':'VR session report';
  render();
}else{
  el('mark').hidden=el('finish').hidden=false;
  el('mark').onclick=async()=>{
    try{await api('mark',true);el('mark').textContent='Marked';setTimeout(()=>el('mark').textContent='Mark freeze',1500);}
    catch{state('Marker failed',true);}
  };
  el('finish').onclick=async()=>{
    try{
      await api('stop',true);stopping=true;
      el('mark').disabled=el('finish').disabled=true;
      state('Stopped · report path in PowerShell');
    }catch{state('Stop failed · check PowerShell',true);}
  };
  poll();
}
