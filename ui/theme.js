'use strict';
(() => {
  const toggle=document.getElementById('theme');
  const root=document.documentElement;
  const key='vr-link-check-theme';
  // Loopback ports can change between launches. Store only the color choice.
  const loopback=location.hostname==='127.0.0.1';
  function apply(theme){
    root.dataset.theme=theme;
    toggle.setAttribute('aria-checked',String(theme==='dark'));
    window.dispatchEvent(new Event('themechange'));
  }
  let saved;
  try{
    saved=loopback?document.cookie.split('; ').find(c=>c.startsWith(key+'='))?.split('=')[1]:localStorage.getItem(key);
  }catch{/* Storage can be unavailable in local files or private windows. */}
  apply(saved==='light'?'light':'dark');
  if(window!==parent){
    toggle.hidden=true;
    window.addEventListener('message',event=>{
      if(event.source===parent && ['light','dark'].includes(event.data?.vrLinkTheme))apply(event.data.vrLinkTheme);
    });
  }
  toggle.onclick=()=>{
    const theme=root.dataset.theme==='dark'?'light':'dark';
    apply(theme);
    try{
      if(loopback)document.cookie=key+'='+theme+'; Path=/; Max-Age=31536000; SameSite=Strict';
      else localStorage.setItem(key,theme);
    }catch{/* Keep the control working even when the choice cannot be saved. */}
  };
})();
