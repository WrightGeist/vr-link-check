'use strict';
const element = id => document.getElementById(id);
const config=document.body.dataset, sender=config.role==='send';
const targets=config.target.split(',').map(Number);
const seconds=Number(config.seconds), target=targets[0], stepSeconds=seconds/targets.length;
element('plan').textContent=(targets.length>1?targets[0]+'–'+targets.at(-1):target)+' Mbps · '+seconds+' s';
const steps=targets.map(rate=>{
  const line=document.createElement('div');
  line.className='step';
  line.textContent=rate+' Mbps';
  const values=['average','bandwidth','playback'].map(()=>{
    const cell=document.createElement('span');
    cell.textContent='—';
    line.append(cell);
    return cell;
  });
  element('steps').append(line);
  return {line,values};
});
element('panel').hidden=!sender;
element('probes').hidden=config.kind==='Preview';
const historyPoints=[];
let lastCount=0;
function displaySteps(count,completed,done=false){
  steps.forEach(({line,values},i)=>{
    const result=completed[i], active=!done && Math.floor(count/stepSeconds)===i;
    line.dataset.state=active?'active':'';
    values[0].textContent=result?result.Mbps.toFixed(2):active?'Live':done?'Not run':'—';
    if(result){
      values[1].textContent=values[1].dataset.grade=result.Bandwidth;
      values[2].textContent=values[2].dataset.grade=result.Playback;
    }
  });
  const left=Math.max(0,seconds-count);
  element('remaining').textContent=done?'Finished':Math.floor(left/60)+':'+String(left%60).padStart(2,'0')+' left';
}
function plotRate(count,row){
  if(count===lastCount)return;
  lastCount=count;
  historyPoints.push({rate:(row.MediaBytes+row.FillBytes)*.008/row.Ms,target:targets[Math.floor((count-1)/stepSeconds)]});
  if(historyPoints.length>60)historyPoints.shift();
  drawRate();
}
window.addEventListener('themechange',drawRate);
function drawRate(){
  const chart=element('chart'), ctx=chart.getContext('2d');
  const ceiling=targets.at(-1)*1.15;
  const palette=getComputedStyle(document.documentElement);
  const normal=palette.getPropertyValue('--accent'),low=palette.getPropertyValue('--warning'),targetColor=palette.getPropertyValue('--ink');
  ctx.clearRect(0,0,600,136);
  for(const [i,p] of historyPoints.entries()){
    const w=600/Math.min(seconds,60), x=i*w, h=132*p.rate/ceiling;
    ctx.fillStyle=p.rate<p.target*.9?low:normal;
    ctx.fillRect(x,136-h,w-2,h);
    ctx.fillStyle=targetColor;
    ctx.fillRect(x,136-132*p.target/ceiling,w,2);
  }
}
function ping(ms){return ms===-1?'timeout':ms<0?'error':ms+' ms';}
let screenLock, locking=false, wakeEnabled=false, peerWake='pending';
let localWake=navigator.wakeLock?'pending':'unsupported';
let hiddenSinceSnapshot=false;
function renderWake(){
  const receiver=sender?peerWake:localWake;
  const device=config.kind==='Preview'?'Receiver':'Headset';
  function wakeText(name,state){
    if(state==='hidden'||state==='frozen')return name+' page '+state;
    const labels={unsupported:'unsupported by browser',denied:'denied',active:'active',pending:'pending',visible:'off',released:'released'};
    return name+' wake lock '+labels[state];
  }
  element('wake').textContent=sender?wakeText('PC',localWake)+' · '+wakeText(device,receiver):wakeText(device,receiver);
  const notes=[];
  if(['hidden','frozen'].includes(receiver))notes.push('Receiver hidden. Bandwidth testing continues while samples arrive.');
  else if(config.kind==='LAN' && receiver!=='active' && receiver!=='pending')notes.push('The browser cannot keep the headset awake. Check its sleep timer before taking it off.');
  if(sender && ['unsupported','released','denied'].includes(localWake))notes.push('Keep the PC awake.');
  if(sender && config.steamvr==='True')notes.push('SteamVR was running at launch. Exit normally for an isolated test.');
  element('hint').textContent=notes.join(' ');
}
function setWake(value){
  if(ended)return;
  if(value==='hidden'||value==='frozen')hiddenSinceSnapshot=true;
  localWake=value;
  renderWake();
  // Keep this small status update alive if the headset suspends the tab.
  fetch('wake',{method:'POST',body:value,keepalive:true}).catch(()=>{});
}
async function keepAwake(){
  if(!wakeEnabled || ended || locking || document.hidden)return;
  if(!navigator.wakeLock)return setWake('unsupported');
  if(screenLock && !screenLock.released)return setWake('active');
  locking=true;
  try{
    const lock=await navigator.wakeLock.request('screen');
    if(ended || document.hidden){await lock.release();return;}
    screenLock=lock;
    setWake('active');
    lock.addEventListener('release',()=>{
      if(screenLock===lock){screenLock=null;setWake(document.hidden?'hidden':'released');}
    });
  }catch{if(!document.hidden)setWake('denied');}
  finally{locking=false;}
}
function trackScreen(){
  wakeEnabled=true;
  keepAwake();
  document.addEventListener('visibilitychange',()=>document.hidden?setWake('hidden'):keepAwake());
  document.addEventListener('freeze',()=>setWake('frozen'));
  document.addEventListener('resume',keepAwake);
  window.addEventListener('pagehide',()=>setWake('hidden'));
}
renderWake();
const canvas=document.querySelector('canvas'),video=document.querySelector('video');
const progress=document.querySelector('progress');
const start=element('start');
const pc=new RTCPeerConnection({iceServers:[],bundlePolicy:'max-bundle'});
const wait=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const controller=new AbortController();
let scene, ended=false, fillBytes=0, presented=0, lastFrame=0, maxGap=0;
element('role').textContent=sender?'PC sender':'Receiver';
function message(title,detail,action,callback){
  element('heading').textContent=title;
  element('detail').textContent=detail;
  element('cover').hidden=false;
  start.hidden=!action;
  start.textContent=action || '';
  start.onclick=()=>{start.hidden=true;callback().catch(fail);};
}
function status(text){element('status').textContent=text;}
async function request(route,body){
  const init=body===undefined?{}:{method:'POST',body};
  const res=await fetch(route,{...init,cache:'no-store',signal:AbortSignal.timeout(12000)});
  if(!res.ok) throw new Error('PC session unavailable');
  return res.text();
}
function formatMetrics(total,media,loss,jitter){
  element('rate').textContent=total.toFixed(1)+' Mbps';
  element('media').textContent=media.toFixed(1)+' Mbps';
  element('loss').textContent=loss===null?'—':loss.toFixed(2)+'%';
  element('jitter').textContent=jitter===null?'—':jitter.toFixed(1)+' ms';
}
function cleanup(){
  element('pair').hidden=true; ended=true;controller.abort();pc.close();scene?.stop();video.srcObject=null;
  screenLock?.release().catch(()=>{});
  element('wake').textContent='Test ended · screen wake requests released';
  element('hint').textContent=sender?'The PC saves the report in the test data folder.':'';
  element('stop').hidden=true;
}
function showResult(r){
  if(ended)return;
  cleanup();
  displaySteps(lastCount,r.Stages,true);
  const best=r.Stages.filter(step=>step.Bandwidth==='PASS').at(-1);
  if(targets.length>1 && best)element('remaining').textContent='Best rate · '+best.Target+' Mbps';
  formatMetrics(r.Mbps,r.MediaMbps,r.Loss,r.JitterMs);
  element('jitterLabel').textContent='Jitter p95';
  message('Bandwidth '+r.Bandwidth+'\nPlayback '+r.Playback,
    r.Reasons.join(' · ') || 'Throughput, audio and video met the test thresholds.');
  if(r.HiddenIntervals)status('Receiver visibility limited · '+r.Frames+' frames recorded');
  else status(r.Frames+' frames · '+r.MaxGapMs+' ms longest gap · '+r.AudioGaps+' silent intervals');
  element('time').textContent=r.Seconds+' s';
  progress.value=r.Seconds;
}
async function fail(error){
  if(ended)return;
  try{
    const result=JSON.parse(await request('stop','failed'));
    showResult(result);
    if(result.Bandwidth==='INCOMPLETE')status(error.message);
  }catch{
    if(ended)return;
    cleanup();
    message('Test interrupted',error.message+' — restart stress in PowerShell to retry.');
    status('Incomplete');
  }
}
element('stop').onclick=async()=>{
  try{showResult(JSON.parse(await request('stop','')));}catch(e){fail(e);}
};
async function signal(type){
  for(let i=0;i<600 && !ended;i++){
    const text=await request(type);
    if(text){
      const description=JSON.parse(text);
      // Use the IP observed by the PC, never a peer address supplied in the answer.
      if(sender && !config.peer)config.peer=await request('peer');
      description.sdp=description.sdp.split('\r\n').flatMap(line=>{
        if(!line.startsWith('a=candidate:'))return [line];
        const fields=line.split(' ');
        if(fields[2].toLowerCase()!=='udp'||fields[7]!=='host')return [];
        fields[4]=config.peer;
        return [fields.join(' ')];
      }).join('\r\n');
      return description;
    }
    await wait(500);
  }
  throw new Error('Pairing timed out');
}
async function publish(description){
  const {type,sdp}=description;
  // Ask the peer for stereo Opus. Only local ICE candidates are used.
  const opus=sdp.match(/a=rtpmap:(\d+) opus\/48000/i)?.[1];
  const lines=sdp.split('\r\n').map(line=>
    opus && line.startsWith('a=fmtp:'+opus+' ') && !line.includes('stereo=') ?
      line+';stereo=1;sprop-stereo=1' : line);
  await pc.setLocalDescription({type,sdp:lines.join('\r\n')});
  for(let i=0;i<100 && pc.iceGatheringState!=='complete';i++)await wait(50);
  await request(type,JSON.stringify(pc.localDescription));
}
async function monitorSender(){
  while(!ended){
    const state=JSON.parse(await request('state'));
    peerWake=state.ReceiverWake;
    renderWake();
    if(state.Ping){
      element('gateway').textContent='Gateway '+ping(state.Ping.Gateway);
      element('headset').textContent='Headset '+ping(state.Ping.Headset);
    }
    if(state.Latest)plotRate(state.Count,state.Latest);
    if(state.Result){showResult(state.Result);return;}
    if(state.Started){
      displaySteps(state.Count,state.Stages);
      status(state.Stale?'Waiting for receiver measurements…':'Streaming · '+(state.Latest?state.Latest.Frames+' frames · '+state.Latest.Lost+' lost · audio '+(state.Latest.Audio?'active':'silent'):'warming up'));
      progress.value=state.Count;
      element('time').textContent=state.Count+' s';
      if(state.Latest)update(state.Latest);
    }
    await wait(700);
  }
}
function showPairing(){
  const preview=config.kind==='Preview';
  const qr=element('qr');
  if(!preview && typeof qrcode==='function'){
    const code=qrcode(0,'M');
    code.addData(config.url);
    code.make();
    const size=code.getModuleCount(), scale=16;
    qr.width=qr.height=(size+8)*scale;
    const ctx=qr.getContext('2d');
    ctx.fillStyle='white';ctx.fillRect(0,0,qr.width,qr.height);
    ctx.fillStyle='black';
    for(let y=0;y<size;y++)for(let x=0;x<size;x++){
      if(code.isDark(y,x))ctx.fillRect((x+4)*scale,(y+4)*scale,scale,scale);
    }
    qr.hidden=false;
  }
  element('pairTitle').textContent=preview?'Open the PC receiver':qr.hidden?'Open on your headset':'Scan with your headset';
  element('pairHint').textContent=preview?'The link opens in a new tab. Move it to a separate window so both pages stay visible.':
    (qr.hidden?'Type':'Or type')+' this address in the headset browser. Choose Start with audio within five minutes.';
  const pairUrl=element('pairUrl');
  pairUrl.textContent=preview?config.url:new URL(config.url).origin;
  if(preview){
    pairUrl.href=config.url;
    pairUrl.target='_blank';
    pairUrl.rel='noopener';
  }
  if(config.pin){
    element('pairHint').textContent=(qr.hidden?'Open':'Or bookmark')+' this address in your headset and enter the code within 5 minutes.';
    element('pin').textContent=config.pin;
  }
  element('pair').hidden=false;
  status(preview?'Waiting for PC receiver':'Waiting for headset');
}
async function send(){
  trackScreen();
  const audio=new AudioContext({sampleRate:48000});
  await audio.resume();
  canvas.hidden=false;
  element('cover').hidden=true;
  scene=makeScene(canvas,audio);
  for(const track of scene.stream.getTracks()){
    const transceiver=pc.addTransceiver(track,{direction:'sendonly',streams:[scene.stream]});
    if(track.kind==='video'){
      const params=transceiver.sender.getParameters();
      params.encodings[0].maxBitrate=Math.min(12000000,target*700000);
      await transceiver.sender.setParameters(params);
    }
  }
  showPairing();
  await publish(await pc.createOffer());
  await pc.setRemoteDescription(await signal('answer'));
  element('pair').hidden=true;
  status((config.kind==='Preview'?'Paired':'Paired with '+config.peer)+' · start the test on the receiver');
  await monitorSender();
}

async function fill(){
  const res=await fetch('fill',{signal:controller.signal});
  const stream=res.body.getReader();
  while(!ended){
    const {done,value}=await stream.read();
    if(done)return;
    fillBytes+=value.byteLength;
  }
}
function onFrame(now){
  if(ended)return;
  if(lastFrame)maxGap=Math.max(maxGap,now-lastFrame);
  lastFrame=now;presented++;
  video.requestVideoFrameCallback(onFrame);
}
async function snapshot(){
  const reports=await pc.getStats();
  const rows=Array.from(reports.values()).filter(s=>s.type==='inbound-rtp' && (s.kind==='audio'||s.kind==='video'));
  const audio=rows.find(s=>s.kind==='audio');
  if(!audio || !rows.some(s=>s.kind==='video') || !Number.isFinite(audio.totalAudioEnergy) ||
     rows.some(s=>!Number.isFinite(s.jitter)||!Number.isFinite(s.packetsLost))) {
    throw new Error('Receiver lacks required A/V statistics');
  }
  const sum=key=>rows.reduce((n,s)=>n+s[key],0);
  const time=performance.now();
  // The first snapshot discards setup and warmup. Carry an ongoing hide
  // across the boundary even if the tab returns before the next snapshot.
  const hidden=hiddenSinceSnapshot || document.hidden;
  hiddenSinceSnapshot=document.hidden;
  const snap={time,bytes:sum('bytesReceived'),fill:fillBytes,received:sum('packetsReceived'),
    lost:sum('packetsLost'),frames:presented,energy:audio.totalAudioEnergy,hidden,
    jitter:Math.round(1e6*Math.max(...rows.map(s=>s.jitter))),gap:Math.round(Math.max(maxGap,time-lastFrame))};
  maxGap=0;
  return snap;
}
function update(row){
  const packets=row.Received+row.Lost;
  formatMetrics((row.MediaBytes+row.FillBytes)*.008/row.Ms,row.MediaBytes*.008/row.Ms,
    packets?100*row.Lost/packets:null,row.JitterUs/1000);
}
async function run(){
  keepAwake();
  video.muted=false; video.volume=.55;
  await video.play();
  element('cover').hidden=true;
  status('Warming up · listen for alternating tones');
  await request('start','');
  fill().catch(e=>{if(!ended)fail(e);});
  await wait(2000);
  let prior=await snapshot();
  const epoch=prior.time;
  lastFrame=epoch; // Don't count a gap that began during warmup.
  for(let i=1;i<=seconds && !ended;i++){
    await wait(Math.max(0,epoch+i*1000-performance.now()));
    if(ended)return;
    const now=await snapshot();
    if(now.time-prior.time>3500)throw new Error('Receiver sampling paused. Check headset sleep and browser visibility');
    const row={Ms:Math.round(now.time-prior.time),MediaBytes:now.bytes-prior.bytes,
      FillBytes:now.fill-prior.fill,Received:now.received-prior.received,
      Lost:Math.max(0,now.lost-prior.lost),JitterUs:now.jitter,Frames:now.frames-prior.frames,
      FrameGapMs:now.gap,Audio:Number(now.energy>prior.energy),ReceiverHidden:Number(now.hidden)};
    prior=now;
    update(row);progress.value=i;
    status(row.Frames+' frames · '+row.FrameGapMs+' ms longest gap · audio '+(row.Audio?'active':'silent'));
    element('time').textContent=targets[Math.floor((i-1)/stepSeconds)]+' Mbps · '+i+' / '+seconds+' s';
    await request('sample',JSON.stringify(row));
  }
  if(!ended)showResult(JSON.parse(await request('finish','')));
}
async function receive(){
  if(config.pair==='True')await request('pair','');
  trackScreen();
  status('Waiting for the PC sender');
  const tracks=new MediaStream();
  video.hidden=false;video.srcObject=tracks;
  pc.ontrack=e=>tracks.addTrack(e.track);
  await pc.setRemoteDescription(await signal('offer'));
  await publish(await pc.createAnswer());
  status('Connecting to the PC');
  video.requestVideoFrameCallback(onFrame);
  await Promise.race([video.play(),wait(12000).then(()=>{throw new Error('No playback. Check the PC sender and local network access');})]);
  for(let i=0;i<150 && !presented;i++)await wait(100);
  if(!presented)throw new Error('No video frames received');
  status('Video ready · set a comfortable volume');
  const sleep=config.kind==='LAN' && seconds>=120?' Taking the headset off? Set its sleep delay longer than the test.':'';
  message('Ready to stream','Listen for a tone switching sides with the L and R markers. Keep this page visible.'+sleep,'Start with audio',run);
}
pc.onconnectionstatechange=()=>{if(pc.connectionState==='failed')fail(new Error('Direct media link failed'));};
if(sender){
  message('Start the PC stream','Keep this window visible. The receiver address will appear here after you start.','Start sender',send);
}else{
  receive().catch(fail);
}
