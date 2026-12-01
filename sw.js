const CACHE='budgent-v9';
const ASSETS=['./','./index.html','./chart.umd.js','./manifest.webmanifest','./icons/icon-192.png','./icons/icon-512.png','./apple-touch-icon.png','./apple-touch-icon-precomposed.png','./lib/exceljs.min.js','./lib/jspdf.umd.min.js','./lib/jspdf.plugin.autotable.min.js','./lib/supabase.js','./config.js'];
self.addEventListener('install',e=>{e.waitUntil(caches.open(CACHE).then(c=>c.addAll(ASSETS)).then(()=>self.skipWaiting()))});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(ks=>Promise.all(ks.filter(k=>k!==CACHE).map(k=>caches.delete(k)))).then(()=>self.clients.claim()))});
self.addEventListener('fetch',e=>{
  if(e.request.method!=='GET') return;
  const isPage = e.request.mode==='navigate' || /\/(index\.html|config\.js)?$/.test(new URL(e.request.url).pathname);
  if(isPage){
    const key=/config\.js$/.test(new URL(e.request.url).pathname)?'./config.js':'./index.html';
    e.respondWith(fetch(e.request).then(res=>{ if(!res.ok) return caches.match(key).then(c=>c||res); const cp=res.clone();caches.open(CACHE).then(c=>c.put(key,cp));return res}).catch(()=>caches.match(key)));
    return;
  }
  e.respondWith(caches.match(e.request,{ignoreSearch:true}).then(r=>r||fetch(e.request).then(res=>{
    if(res.ok && new URL(e.request.url).origin===location.origin){const cp=res.clone();caches.open(CACHE).then(c=>c.put(e.request,cp))}
    return res;
  }).catch(()=>caches.match('./index.html'))));
});
