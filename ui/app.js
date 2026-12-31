'use strict';
const $=id=>document.getElementById(id);
const icon=name=>'<svg aria-hidden="true"><use href="#'+name+'"/></svg>';
const modes={
  quick:{title:'Quick check',description:'Test five speeds before you play.',duration:'75 sec',action:'Start quick check'},
  wired:{title:'Wired VR',description:'Track USB, displays and frame timing.',duration:'Optional timer',action:'Start wired monitoring'},
  monitor:{title:'Monitor a game',description:'Record Steam Link and network performance.',duration:'Manual stop',action:'Start monitoring'},
  sweep:{title:'Full speed test',description:'Check stability at five speeds.',duration:'10 min',action:'Start full test'},
  fixed:{title:'Fixed speed test',description:'Set one speed and a duration.',duration:'Custom',action:'Start fixed test'},
  preview:{title:'PC preview',description:'Try playback without a headset.',duration:'15 sec',action:'Start preview'}
};
let mode='quick', home={},run={},page='start',active=false,frameReady=false,closed=false,generation=0,loading=false;
function add(parent,tag,text,cls){
  const e=document.createElement(tag);
  if(text!=null)e.textContent=text;
  if(cls)e.className=cls;
  parent.append(e);return e;
}
async function api(route,body){
  const options={cache:'no-store',signal:AbortSignal.timeout(30000)};
  if(body!==undefined){options.method='POST';options.body=body;}
  let res;
  try{res=await fetch(document.body.dataset.api+route,options);}
  catch{throw Error('Cannot reach the launcher. Make sure its window is open, then reload this page.');}
  const text=await res.text();
  if(route==='open' && res.headers.get('content-type')?.startsWith('text/plain'))return text;
  const data=JSON.parse(text);
  if(data.error)throw Error(data.error);
  return data;
}
function showError(message=''){
  $('error').hidden=!message;$('error').textContent=message;
  if(message)$('error').scrollIntoView({block:'nearest'});
}
function navigate(name){
  page=name;
  for(const node of document.querySelectorAll('main>section'))node.hidden=node.id!==name;
  for(const btn of document.querySelectorAll('nav button')){
    if(btn.dataset.page===(name==='analysis'?'history':name))btn.setAttribute('aria-current','page');
    else btn.removeAttribute('aria-current');
  }
  document.querySelector('nav').hidden=$('exit').hidden=['live','closed'].includes(name);
  showError();window.scrollTo(0,0);
}
function updateGuide(){
  const guide=$('guide');
  guide.replaceChildren();
  const timing=mode==='quick'?'15 sec':'2 min';
  const items=mode==='wired'?[['Connection','USB / DisplayPort'],['Pairing','None']]:
    mode==='monitor'?[['Recording','PC + SteamVR'],['Headset ping','Optional'],['Stop','Manual']]:
    mode==='preview'?[['Speed','75 Mbps'],['Duration','15 sec'],['Receiver','This PC']]:
    mode==='fixed'?[]:[['Speed range','50–250 Mbps'],['Steps','5 speeds'],['Per speed',timing]];
  guide.hidden=!items.length;
  for(const [label,value] of items){
    const item=add(guide,'div');
    add(item,'dt',label);add(item,'dd',value);
  }
}
function usesPairingLink(){
  return ['quick','sweep','fixed'].includes(mode) && $('pairMode').value==='scan';
}
function updatePairing(){
  const test=['quick','sweep','fixed'].includes(mode);
  $('pairBlock').hidden=!test;
  const pair=usesPairingLink();
  $('pairHint').hidden=!pair;
  $('ipBlock').hidden=mode==='preview'||mode==='wired'||pair;
  $('ip').disabled=$('ipBlock').hidden;
  $('ip').required=test&&!pair;
  document.querySelector('[for=ip]').textContent='Headset IP address'+(mode==='monitor'?' (optional)':'');
  $('sleepTip').hidden=mode!=='sweep' && !(mode==='fixed' && Number($('duration').value)>60);
}
$('pairMode').onchange=$('duration').onchange=updatePairing;
function choose(key){
  mode=key;showError();
  for(const btn of $('modes').children)btn.setAttribute('aria-pressed',btn.dataset.mode===key);
  updateGuide();
  updatePairing();
  $('timerBlock').hidden=key!=='wired';
  $('custom').hidden=key!=='fixed';
  $('mbps').disabled=key!=='fixed';
  $('notice').textContent=key==='wired'?'For Pimax, Index and other PC headsets. Connect your headset and play normally. SteamVR adds frame timing. Windows device changes and available Pimax logs are recorded even without SteamVR.':
    key==='monitor'?'Start recording, then play through Steam Link. Mark freezes as they happen. Select Finish to save.':
    key==='preview'?'Open the sender and receiver in separate windows. Keep both visible to check video and audio on this PC.':
    (home.steam?'Exit SteamVR for an isolated test. ':'')+
    'Use a trusted network. Keep both browsers visible and the headset awake.';
  $('go').innerHTML=modes[key].action+icon('arrow');
  $('go').disabled=!!home.busy||loading;
  $('runName').textContent=modes[key].title;
}
for(const [key,{title,description,duration}] of Object.entries(modes)){
  const btn=add($('modes'),'button',null,'mode');
  btn.dataset.mode=key;
  add(btn,'span',null,'radio');
  const copy=add(btn,'span',null,'copy');
  add(copy,'b',title);add(copy,'small',description);
  add(btn,'span',duration,'duration');
  btn.onclick=()=>choose(key);
}
$('findIp').onclick=()=>{
  $('ipHelp').hidden=!$('ipHelp').hidden;
  $('findIp').setAttribute('aria-expanded',String(!$('ipHelp').hidden));
};
function sessionDate(id){
  return id.slice(0,4)+'-'+id.slice(4,6)+'-'+id.slice(6,8)+' '+id.slice(9,11)+':'+id.slice(11,13)+':'+id.slice(13,15);
}
function list(parent,entries){
  parent.replaceChildren();
  if(!entries.length){
    add(parent,'p','No sessions recorded yet.');
    return;
  }
  const head=add(parent,'div',null,'columns');
  for(const label of ['Session','Date','Local time','Report'])add(head,'span',label);
  for(const entry of entries){
    const btn=add(parent,'button',null,'session');
    const [date,time]=sessionDate(entry.id).split(' ');
    add(btn,'b',entry.title);
    add(btn,'span',date);add(btn,'span',time);
    add(btn,'span',entry.done?'Saved':'Raw data',entry.done?'status saved':'status');
    btn.insertAdjacentHTML('beforeend',icon('chev'));
    btn.onclick=()=>viewResult(entry);
  }
}
async function refresh(){
  home=await api('home');
  list($('recent'),home.history.slice(0,3));list($('historyList'),home.history);
  $('last').replaceChildren();
  if(home.address){
    const reuse=add($('last'),'button','Use last address · '+home.address,'link');
    reuse.type='button';reuse.onclick=()=>{$('ip').value=home.address;$('ip').focus();};
    $('last').append('  ·  Check it on your headset first.');
  }
  $('port').hidden=home.busy;
  $('port').textContent='Port '+home.port+' available';
  $('busy').hidden=!home.busy;
  $('busy').textContent='Another session may be using port '+home.port+'. If you’re monitoring a game, select Finish in its dashboard, then check again. ';
  if(home.busy){
    const a=add($('busy'),'a','Open local dashboard');
    a.href='http://127.0.0.1:'+home.port;a.target='_blank';a.rel='noopener';
    const retry=add($('busy'),'button','Check again','link');
    retry.onclick=()=>refresh().catch(e=>showError(e.message));
    retry.style.marginLeft='12px';
  }
  choose(mode);
}
for(const btn of document.querySelectorAll('[data-page]'))btn.onclick=()=>{
  navigate(btn.dataset.page);
  if(page!=='help')refresh().catch(e=>showError(e.message));
};
$('exit').onclick=async()=>{
  try{await api('quit','');closed=true;navigate('closed');}
  catch(e){showError(e.message);}
};
$('folder').onclick=()=>api('folder','').catch(e=>showError(e.message));
function syncFrameTheme(){
  const frame=$('frame').querySelector('iframe');
  if(frame)frame.contentWindow.postMessage({vrLinkTheme:document.documentElement.dataset.theme},new URL(frame.src).origin);
}
window.addEventListener('themechange',syncFrameTheme);
function enterRun(state){
  active=true;
  if(page!=='live'){
    navigate('live');$('running').textContent='Preparing the session…';
    $('stop').disabled=false;$('stop').textContent='End session';
  }
  $('runName').textContent=modes[state.mode||mode].title;
  if(!state.ready||frameReady)return;
  frameReady=true;
  const info=$('running');info.replaceChildren();
  if(state.mode==='wired'){
    info.textContent='Recording on this PC. Play normally. Mark a freeze to review the preceding five seconds, then choose Finish or let the timer save your recording.';
  }else if(state.mode==='monitor'){
    info.textContent='Recording now. Connect through Steam Link and play. Mark any freeze when convenient, then choose Finish for your results.';
  }else{
    info.append('1. Click Start sender below. ');
    if(state.mode==='preview'){
      info.append('2. ');
      const a=add(info,'a','Open the receiver window');
      a.href=state.receiver;a.target='_blank';a.rel='noopener';
      a.onclick=e=>{
        e.preventDefault();
        window.open(state.receiver,'receiver','popup,width=860,height=790,noopener');
      };
      info.append(' and keep both windows visible. ');
    }else{
      info.append('2. Scan the QR code with your headset or open the address in its browser and enter the code if prompted. ');
    }
    info.append('3. Choose Start with audio within five minutes.');
  }
  const frame=add($('frame'),'iframe');
  frame.allow='autoplay; screen-wake-lock';
  frame.title=$('runName').textContent;
  frame.onload=syncFrameTheme;
  frame.src='http://127.0.0.1:'+state.port+'/';
}
$('setupForm').onsubmit=async e=>{
  e.preventDefault();showError();generation++;loading=true;$('go').disabled=true;
  try{
    await api('start',JSON.stringify({mode,pair:usesPairingLink(),address:$('ip').disabled?'':$('ip').value.trim(),duration:Number($(mode==='wired'?'timer':'duration').value),speed:Number($('mbps').value)}));
    enterRun({mode});
  }catch(err){showError(err.message);}
  finally{loading=false;$('go').disabled=!!home.busy;}
};
$('stop').onclick=async()=>{
  $('stop').disabled=true;
  try{await api('stop','');$('stop').textContent='Finishing…';}
  catch(e){$('stop').disabled=false;showError(e.message);}
};
async function poll(){
  if(closed)return;
  try{
    if(!loading){
      const token=generation;
      const state=await api('state');
      if(loading||closed||token!==generation)return;
      if(state.running)enterRun(state);
      else if(active){
        active=false;frameReady=false;$('frame').replaceChildren();
        navigate('start');await refresh();
        const entry=home.history.find(x=>x.id===state.finished);
        if(state.failure)showError(state.failure);
        else if(entry)await viewResult(entry,state.note);
        else showError((state.note||'No readings were saved.')+' Start again when you’re ready to pair.');
      }
    }
  }catch(err){
    if(active){active=false;frameReady=false;$('frame').replaceChildren();navigate('start');}
    if(!closed)showError(err.message);
  }finally{if(!closed)setTimeout(poll,active?750:2500);}
}
function table(parent,headers,rows,cls=''){
  const el=add(add(parent,'div',null,'scroll'),'table',null,cls);
  const tr=add(add(el,'thead'),'tr');
  for(const h of headers)add(tr,'th',h);
  const body=add(el,'tbody');
  for(const row of rows){
    const line=add(body,'tr');
    for(const [i,text] of row.entries()){
      const td=add(line,'td',text);
      td.dataset.label=headers[i];
      if(['PASS','FAIL','INCONCLUSIVE','INCOMPLETE'].includes(text))td.dataset.grade=text;
    }
  }
}
function stats(parent,items){
  const box=add(parent,'div',null,'stats');
  for(const [title,value] of items){
    const item=add(box,'div',title);
    add(item,'b',value);
  }
}
function card(title,note,alert=false){
  const box=add($('report'),'section',null,'panel conclusion'+(alert?' warn':''));
  add(box,'h2',title);add(box,'p',note);return box;
}
function metric(v,unit,digits){return Number.isFinite(v)?v.toFixed(digits)+unit:'—';}
function duration(seconds){
  const s=Math.round(seconds);
  if(s<60)return s+' sec';
  return Math.floor(s/60)+' min'+(s%60?' '+s%60+' sec':'');
}
function stressAnalysis(steps,note,visibility){
  if(!steps.length){
    card('No finished steps','The test may still be running, or it ended before the first step completed. Check that both pages are open and the receiver is playing.',true);
    return;
  }
  const preview=steps[0].Kind==='Preview';
  const best=steps.filter(x=>x.Bandwidth==='PASS').sort((a,b)=>b.Target-a.Target)[0];
  const partial=steps.some(x=>x.Bandwidth==='INCOMPLETE');
  const low=steps.find(x=>x.Bandwidth==='FAIL');
  const impaired=steps.find(x=>x.Playback==='FAIL');
  const unverified=steps.filter(x=>x.Playback==='INCONCLUSIVE');
  const retry=unverified.length && !partial && !low && !impaired;
  const title=partial?'Some measurements are incomplete':low?'The connection fell below target':impaired?'The stream had playback issues':retry?'Bandwidth passed. Playback needs confirmation.':preview?'The PC preview passed':'Your connection met the test targets';
  const advice=note?[note]:[];
  if(visibility)advice.push(visibility.Explanation,visibility.Evidence);
  if(preview && !retry)advice.push('This checked the software on this PC. Run a quick check with your headset to test Wi-Fi.');
  else if(!preview && best && !retry)advice.push('The highest speed that passed the bandwidth check was '+best.Target+' Mbps. This includes extra test traffic, so it is not a recommended game bitrate.');
  if(partial)advice.push('Retry with both pages visible. A missing measurement leaves the affected step incomplete.');
  if(low)advice.push('At '+low.Target+' Mbps the average was below 90% of target. Pause other downloads and repeat at a lower speed near the router.');
  if(impaired){
    if(impaired.Reasons.some(reason=>/jitter|packet loss/.test(reason)))advice.push('Media packets were lost or arrived unevenly. Retry closer to the router with other traffic paused.');
    else advice.push('Audio or video was interrupted while the player was visible. '+(preview?'Close busy apps and repeat the preview.':'Try PC preview to check whether this also happens without Wi-Fi.'));
  }
  if(!preview&&!partial&&!low&&!impaired&&!retry)advice.push('If you still see freezes in a game, use Monitor a game to record the PC and Steam Link together.');
  const result=card(title,advice.join(' '),partial||low||impaired||retry);
  if(retry && visibility){
    const target=unverified[0].Target;
    const fixed=!preview && unverified.length===1;
    const action=preview?'Set up PC preview':fixed?'Set up a 1-minute test at '+target+' Mbps':'Set up a quick check';
    const next=add(result,'p',visibility.Retry);
    add(next,'button',action,'link').onclick=()=>{
      if(fixed){$('mbps').value=target;$('duration').value='60';}
      choose(preview?'preview':fixed?'fixed':'quick');
      navigate('start');
      refresh().catch(e=>showError(e.message));
    };
  }
  stats(result,[['Measured time',duration(steps.reduce((n,x)=>n+x.Seconds,0))],['Bandwidth passed',steps.filter(x=>x.Bandwidth==='PASS').length+' of '+steps.length],['Playback passed',steps.filter(x=>x.Playback==='PASS').length+' of '+steps.length]]);
  table(result,['Target','Received','Bandwidth','Playback','RTP loss','Jitter p95'],steps.map(s=>[
    s.Target+' Mbps',metric(s.Mbps,' Mbps',2),s.Bandwidth,s.Playback,metric(s.Loss,'%',3),metric(s.JitterMs,' ms',2)
  ]),'rates');
  add(result,'p','Bandwidth passes at 90% of target. Playback checks sound, video and packet delivery. Jitter shows how much packet timing varied. The test allows up to 30 ms at the 95th percentile.');
}
function wiredAnalysis(rows,events){
  const samples=rows.filter(r=>r.frames>0);
  const sum=key=>samples.reduce((n,r)=>n+r[key],0);
  const frames=sum('frames'),missing=sum('missing');
  const mean=key=>metric(samples.reduce((n,r)=>n+r[key]*r.frames,0)/frames,' ms',2);
  const changes=events.filter(e=>['USB','DisplayPort','SteamVR','Pimax'].includes(e.kind));
  const advice=[];
  if(!frames)advice.push('No SteamVR frames were captured. For timing, play through SteamVR while recording.');
  if(missing)advice.push(missing+' frame records were unavailable and excluded from totals.');
  if(changes.length)advice.push('Compare device and log events with your freeze markers before checking a cable. Windows changes cover the whole PC.');
  else advice.push('No connection events appeared in the available sources. Direct-mode displays and very brief interruptions can be invisible to Windows.');
  if(sum('dropped'))advice.push('Try a lower render resolution and compare dropped frames over a similar run.');
  const box=card('Wired VR · '+duration((rows.at(-1).t-rows[0].t)/1000),advice.join(' '),!!sum('dropped')||!!missing);
  stats(box,[['Frames captured',frames?frames.toLocaleString():'—'],['Dropped',frames?sum('dropped'):'—'],['Reprojected',frames?sum('reprojected'):'—'],['Device / log events',changes.length]]);
  if(frames)table(box,['Mean CPU','Mean GPU','Compositor CPU','Compositor GPU'],[['cpuMs','gpuMs','compCpu','compGpu'].map(mean)]);
  const sources=[['USB','USB'],['DisplayPort','DisplayPort'],['Pimax logs','pimaxLogs'],['SteamVR logs','steamLogs']];
  add(box,'p',sources.map(([label,key])=>label+' · '+(rows.some(r=>r[key]>0)?'detected':rows.some(r=>r[key]===0)?'none found':'unavailable')).join('   /   '));
  if(events.length){
    add(box,'h3','Timeline');
    table(box,['Time','Source','Event'],events.slice(-100).map(e=>[new Date(e.t).toTimeString().slice(0,8),e.kind,e.text]));
    if(events.length>100)add(box,'p','Showing the last 100 events. Open the saved dashboard for the full timeline.');
  }
}
function gameAnalysis(text){
  const rows=[];
  for(const line of text.split('\n')){
    if(!line.trim())continue;
    try{const sample=JSON.parse(line);if(Number.isFinite(sample.t)&&Array.isArray(sample.events))rows.push(sample);}
    catch{/* A live file may end partway through a sample. */}
  }
  if(!rows.length){card('No readings yet','Wait a few seconds for a sample and open these results again.',true);return;}
  const ev=rows.flatMap(x=>x.events).filter(e=>Number.isFinite(e?.t)).sort((a,b)=>a.t-b.t);
  if(rows[0].wired)return wiredAnalysis(rows,ev);
  const frames=ev.filter(e=>e.kind==='Frames'&&e.frames>0);
  const marks=ev.filter(e=>e.kind==='Mark');
  const groups=[];
  for(const e of ev){
    if(e.kind!=='Reset')continue;
    let g=groups.at(-1);
    if(!g||e.t-g.end>3000){g={t:e.t,n:0};groups.push(g);}
    g.end=e.t;g.n++;
  }
  const pct=key=>{
    const list=rows.map(x=>x[key]).filter(Number.isFinite).sort((a,b)=>a-b);
    return metric(list[Math.ceil(list.length*.95)-1],'%',1);
  };
  const probes=rows.filter(x=>Number.isFinite(x.headset));
  const timeouts=probes.filter(x=>x.headset===-1).length;
  const hints=[];
  if(groups.length)hints.push('Steam Link tried to restart its stream. Taking off the headset can cause the same pattern. Compare the times below with freezes you actually saw.');
  else if(frames.length)hints.push('Steam Link reported frames without restarting the stream. Brief stutters can still happen between samples.');
  else hints.push('There were no Steam Link frame reports here. Connect through Steam Link and leave the monitor running while you play.');
  const slow=key=>rows.filter(r=>r[key]===-1||r[key]>=r.limit).length;
  const checks=n=>n+(n===1?' check':' checks');
  if(slow('gateway'))hints.push('The router was slow or unreachable on '+checks(slow('gateway'))+'. Check the PC’s connection to the router.');
  if(!probes.length)hints.push('Add the headset address next time to compare its response with the router.');
  else if(timeouts)hints.push('The headset missed '+timeouts+' of '+probes.length+' pings. It may have been asleep or unreachable. Check the address while it is awake.');
  else if(slow('headset'))hints.push('The headset responded slowly on '+checks(slow('headset'))+'. Try playing closer to the router.');
  if(marks.length)hints.push('You marked '+marks.length+' possible freeze'+(marks.length===1?'':'s')+'.');
  const result=card(groups.length?groups.length+' possible stream interruption'+(groups.length===1?'':'s'):frames.length?'No stream resets detected':'No confirmed gameplay data',hints.join(' '),groups.length||!frames.length||slow('headset')||slow('gateway'));
  stats(result,[['Recording length',duration((rows.at(-1).t-rows[0].t)/1000)],['Frames not displayed',frames.length?frames.reduce((n,x)=>n+x.missed,0).toLocaleString():'—'],['GPU use · p95',pct('gpu')],['Video encoder · p95',pct('encoder')]]);
  const incidents=[...groups,...marks].sort((a,b)=>a.t-b.t);
  let index=0;
  if(incidents.length){
    add(result,'h3','What happened nearby');
    const lines=incidents.map(e=>{
      while(index<rows.length&&rows[index].t<e.t-4000)index++;
      const span=[];
      for(let i=index;i<rows.length&&rows[i].t<=(e.end||e.t)+2000;i++)span.push(rows[i]);
      const issue=key=>span.some(r=>r[key]===-1||r[key]>=r.limit);
      const saturated=span.some(r=>r.gpu>=95||r.encoder>=95);
      let note='No clear cause in the nearby readings';
      if(!span.length)note='No readings nearby';
      else if(issue('gateway'))note='Router response was slow or missing. Check the wired connection.';
      else if(issue('headset'))note='Headset response was slow or missing. Check sleep and Wi-Fi.';
      else if(saturated)note='High GPU or encoder use. Try reducing graphics settings.';
      return [new Date(e.t).toTimeString().slice(0,8),e.kind==='Mark'?'Marked by you':e.n+(e.n===1?' reset':' resets'),note];
    });
    table(result,['Time','Event','What to check'],lines);
  }
  add(result,'p','The p95 usage figures show the level at or below which 95% of samples fell. These readings cover all apps. Nearby events are clues, not proof of a cause.');
}
async function viewResult(entry,note){
  navigate('analysis');
  const panel=$('report');panel.replaceChildren();
  add(panel,'h1',entry.title);add(panel,'p',sessionDate(entry.id));
  const status=add(panel,'p','Reading your measurements…');
  try{
    const result=await api('open',entry.id);
    if(!status.isConnected)return;
    status.remove();
    if(entry.type==='stress')stressAnalysis(result.steps,note,result.visibility);
    else gameAnalysis(result);
    if(entry.done){
      const details=add(panel,'p','Detailed file in the recordings folder · '+(entry.type==='stress'?'report-':entry.type+'-')+entry.id+'.html');
      details.style.overflowWrap='anywhere';
      add(details,'button','Open recordings folder','link').onclick=$('folder').onclick;
    }else add(panel,'p','This is a snapshot. The recording may still be running. Finish it to save the full report.');
  }catch(err){if(!status.isConnected)panel.append(status);status.textContent=err.message;}
}
choose(mode);
refresh().catch(e=>showError(e.message)).finally(poll);
