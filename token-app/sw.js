// Bump the version whenever a file changes.
const C='gd-token-v36',F=['./','index.html','manifest.webmanifest','logo-192.png','logo-512.png','img/logo.png','img/lassi.jpg','img/garam.jpg','img/bottle.jpg','img/jalebi.jpg'];
self.addEventListener('install',e=>{e.waitUntil(caches.open(C).then(c=>c.addAll(F.map(f=>new Request(f,{cache:'reload'})))));self.skipWaiting()});
// Only this app's own old caches are removed, never another app's.
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x.startsWith('gd-token-')&&x!==C).map(x=>caches.delete(x)))).then(()=>self.clients.claim())));
// The saved copy opens at once, a slow internet never holds the screen back. A new version comes whole with a new sw.js; the page reloads itself when idle.
self.addEventListener('fetch',e=>{const u=new URL(e.request.url);if(e.request.method!=='GET'||u.origin!==location.origin)return;
 e.respondWith(caches.open(C).then(c=>c.match(e.request,{ignoreSearch:true})).then(r=>r||fetch(e.request)))});
