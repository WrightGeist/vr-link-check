// Original 720p motion and stereo sync pattern. Capture synthetic sources only.
function makeScene(canvas, audio) {
  const ctx = canvas.getContext('2d', { alpha: false });
  const sky = document.createElement('canvas');
  sky.width = 1280; sky.height = 720;
  const g = sky.getContext('2d');
  const gradient = g.createLinearGradient(0,0,0,420);
  ['#131944','#563f87','#e06b93','#ffbc88'].forEach((c,i) => gradient.addColorStop(i/3,c));
  g.fillStyle = gradient; g.fillRect(0,0,1280,720);
  for (let i=0; i<170; i++) {
    g.fillStyle = 'rgba(255,243,227,.5)';
    g.fillRect((i*677)%1280, i*i*13%208, i%3+1, 1.4);
  }
  const halo = g.createRadialGradient(734,290,78,734,290,290);
  halo.addColorStop(0,'#ffb58999'); halo.addColorStop(1,'#ff857000');
  g.fillStyle = halo; g.fillRect(404,0,652,620);
  g.fillStyle = '#ffe3a2'; g.beginPath(); g.arc(734,290,85,0,Math.PI*2); g.fill();
  ['#9d537f','#693e74','#372c5e','#211f46'].forEach((color,i) => {
    g.fillStyle=color; g.beginPath(); g.moveTo(0,720);
    for(let x=0;x<=1310;x+=26) {
      const ridge = Math.sin(x*.019+2*i)*42+Math.sin(x*.061+i)*20+Math.sin(x*.009+i)*55;
      g.lineTo(x,337+i*22+(ridge-121)*Math.min(1,Math.abs(x-645)/550));
    }
    g.lineTo(1280,720); g.fill();
  });

  // Seed once so texture follows the world and successive runs see the same detail.
  let seed=7421;
  function random(){
    seed=(Math.imul(seed,1664525)+1013904223)>>>0;
    return seed/4294967296;
  }

  // One repeat covers eight marker posts. Cache grit, tire wear, paint and shadows
  // so the live test only has to project thin horizontal bands of the surface.
  const road=document.createElement('canvas');
  const repeat=2048;
  road.width=1920;road.height=repeat+256;
  const asphalt=road.getContext('2d',{alpha:false});
  asphalt.fillStyle='#1c3349';asphalt.fillRect(0,0,1920,repeat);
  asphalt.fillStyle='#343852';asphalt.fillRect(360,0,1200,repeat);
  for(const side of [-1,1]){
    const edge=960+side*600;
    asphalt.fillStyle='#f9b584';asphalt.fillRect(edge-12,0,24,repeat);
    for(let i=0;i<32;i++){
      asphalt.fillStyle=i%2?'#be516f':'#f2ddd1';
      asphalt.fillRect(edge+side*37-20,i*64,40,64);
    }
    asphalt.fillStyle='#fae9d7';
    for(let i=0;i<8;i++)asphalt.fillRect(960+side*200-7,i*256,14,112);
    for(const lane of [-1,0,1]){
      for(let i=0;i<65;i++){
        asphalt.fillStyle='rgba(8,14,36,.12)';
        asphalt.fillRect(960+400*lane+side*103+random()*54-27,0,1+random()*4,repeat);
      }
    }
  }
  for(let i=0;i<98000;i++){
    const x=random()*1920,y=random()*repeat;
    const verge=Math.abs(x-960)>660;
    asphalt.fillStyle=verge?(random()<.5?'#6281798c':'#101931bb'):
      (random()<.5?'#abbad95c':'#060b21a0');
    asphalt.fillRect(x,y,1+random()*(verge?14:5),1+random()*6);
  }
  for(let i=0;i<6;i++){
    const side=i%2?1:-1;
    const y=130+i*326+random()*85;
    asphalt.save();
    asphalt.translate(960+side*700,y);
    asphalt.transform(-side,0.12,0,1,0,0);
    asphalt.fillStyle='#0b10264a';
    const length=430+random()*640;
    asphalt.fillRect(0,-10,length,20);
    for(let j=0;j<100;j++){
      const x=random()*length;
      asphalt.fillRect(x,(random()-.5)*215*(1-x/length),random()*100+12,random()*18+3);
    }
    asphalt.restore();
  }
  // Extend the tile through the seam for bands spanning two repeats.
  asphalt.drawImage(road,0,0,1920,256,0,repeat,1920,256);

  // Scale the roadside pines with depth.
  const tree=document.createElement('canvas');
  tree.width=220;tree.height=510;
  const pine=tree.getContext('2d');
  pine.fillStyle='#13182d';pine.fillRect(99,220,22,290);
  for(let i=0;i<12;i++){
    const w=30+i*7, y=i*29;
    pine.fillStyle=i%2?'#19223b':'#1b2740';
    pine.beginPath();pine.moveTo(110,y);pine.lineTo(110-w,y+121);
    pine.lineTo(110+w,y+121);pine.fill();
    pine.fillStyle='#343053';pine.beginPath();pine.moveTo(110,y);
    pine.lineTo(110+w,y+121);pine.lineTo(110+w*.44,y+94);pine.fill();
  }
  // Small branch clusters and roadside shrubs create moving high-frequency edges.
  for(let i=0;i<1150;i++){
    const y=44+random()*395;
    const offset=(random()-.5)*y*.45;
    pine.fillStyle=offset>0?'#69709670':'#0c172986';
    pine.fillRect(110+offset,y,random()*10+2,random()*5+1);
  }
  const shrubs=document.createElement('canvas');
  shrubs.width=400;shrubs.height=144;
  const leaves=shrubs.getContext('2d');
  const colors=['#142637','#25445a','#36605d','#58817a','#a08569'];
  for(let i=0;i<1700;i++){
    const x=random()*400;
    const height=(.38+.22*Math.sin(x*.053)+.36*Math.sin(x*.008))*124;
    const h=random()*height;
    leaves.fillStyle=colors[Math.floor(random()*3+2*h/height)];
    leaves.fillRect(x,144-h,3+random()*13,4+random()*10);
  }
  const out = audio.createMediaStreamDestination();
  const tone = audio.createOscillator(), volume = audio.createGain(), pan = audio.createStereoPanner();
  volume.gain.value = 0;
  tone.connect(volume).connect(pan).connect(out);
  tone.start();
  let next=0, animation;
  const epoch = audio.currentTime+.1;
  function draw() {
    const t=Math.max(0,audio.currentTime-epoch);
    while (next < t+.4) {
      const at=epoch+next;
      tone.frequency.setValueAtTime([392,494,587,494][next%4],at);
      pan.pan.setValueAtTime(next%2 ? .85 : -.85,at);
      volume.gain.linearRampToValueAtTime(.002,at);
      volume.gain.linearRampToValueAtTime(.085,at+.022);
      volume.gain.exponentialRampToValueAtTime(.002,at+.48);
      next++;
    }
    ctx.drawImage(sky,0,0);
    ctx.fillStyle='#121c38';ctx.fillRect(0,400,1280,320);
    const center = z => 640+95*Math.sin(t*.66+z*4)*(1-z);
    const point = (z,w) => [center(z)+w*600*z,400+320*z];
    const travel=t*4;
    for(let y=10;y<320;y+=2){
      const z=(y+1)/320;
      const world=travel+320/(y+2);
      const srcY=repeat-(world*256)%repeat;
      const depth=Math.min(256,256*(320/y-320/(y+2)));
      ctx.drawImage(road,0,srcY,1920,depth,center(z)-960*z,400+y,1920*z,2);
    }
    for(let i=48;i>0;i--){
      const d=i+1-travel%1,z=1/d;
      const index=i+Math.floor(travel);
      for(const side of [-1,1]) {
        for(let lane=0;lane<3;lane++){
          const [px,py]=point(z,side*(1.35+lane*.57+.12*Math.sin(index*12+lane)));
          const size=z*(.8+.45*Math.sin(index*4+side+lane));
          ctx.drawImage(tree,px-110*size,py-510*size,220*size,510*size);
        }
        for(let k=0;k<3;k++){
          const scale=1/(d-k/3);
          const [bx,by]=point(scale,side*1.52);
          const height=scale*(130+62*Math.sin(index*7+k+side));
          ctx.drawImage(shrubs,bx-225*scale,by-height,450*scale,height);
        }
        const [x,y]=point(z,side*1.14);
        ctx.fillStyle='#151b32'; ctx.fillRect(x-7*z,y-140*z,14*z,140*z);
        ctx.fillStyle='#62ecd9';ctx.fillRect(x-6*z,y-139*z,12*z,72*z);
      }
    }
    ctx.fillStyle='#11172bdd'; ctx.fillRect(42,38,262,94);
    ctx.fillStyle='#77f4dc'; ctx.font='bold 18px system-ui';ctx.fillText('A/V   •   SYNC CHECK',61,69);
    ctx.fillStyle='white';ctx.font='bold 34px monospace';ctx.fillText(t.toFixed(2).padStart(7,'0')+' s',60,111);
    const right=Math.floor(t)%2;
    for(let i=0;i<2;i++){
      ctx.globalAlpha=i===right ? 1 : .36;
      ctx.fillStyle='#0b1629';ctx.beginPath();ctx.arc(1100+i*80,84,33,0,Math.PI*2);ctx.fill();
      ctx.fillStyle='#78ffe2';ctx.font='bold 28px system-ui';ctx.fillText(i?'R':'L',1091+i*80,94);
    }
    ctx.globalAlpha=1;
    animation=requestAnimationFrame(draw);
  }
  draw();
  const stream=canvas.captureStream(60);
  stream.addTrack(out.stream.getAudioTracks()[0]);
  return {stream,stop(){cancelAnimationFrame(animation);tone.stop();stream.getTracks().forEach(t=>t.stop());audio.close();}};
}
