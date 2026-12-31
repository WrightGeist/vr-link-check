'use strict';
const display=document.querySelector('output'), message=document.querySelector('[role=status]');
let code='', busy=false;
async function press(key){
  if(busy)return;
  if(key==='Clear')code='';
  else if(key==='Back')code=code.slice(0,-1);
  else code+=key;
  display.textContent=code.padEnd(3,'–');
  if(code.length!==3)return;
  busy=true;
  message.textContent='Connecting…';
  try{
    const response=await fetch('/join',{method:'POST',body:code});
    const path=await response.text();
    if(/^\/[a-f0-9]{16}$/.test(path)){location.replace(path);return;}
    if(path==='locked'){message.textContent='Code closed. Scan the QR or restart the test on your PC.';return;}
    if(path!=='wrong')throw Error();
    message.textContent='Wrong code. Check the PC and try again.';
  }catch{
    message.textContent='Check that the PC test is still waiting, then try again.';
  }
  busy=false;
  press('Clear');
}
for(const key of [...'123456789','Clear','0','Back']){
  const button=document.createElement('button');
  button.textContent=key;
  button.onclick=()=>press(key);
  document.querySelector('div').append(button);
}
document.addEventListener('keydown',event=>{
  if(event.repeat||event.ctrlKey||event.metaKey||event.altKey)return;
  if(/^[0-9]$/.test(event.key))press(event.key);
  if(event.key==='Backspace')press('Back');
});
