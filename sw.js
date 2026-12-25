const CACHE_NAME="scrimhub-shell-v19";
const APP_SHELL=["/","/index.html","/manifest.webmanifest","/icons/icon.svg","/results.js","/transparency.js","/roster.js","/assistant.js","/offline.html"];
self.addEventListener("install",event=>{
 event.waitUntil(caches.open(CACHE_NAME).then(cache=>cache.addAll(APP_SHELL)).then(()=>self.skipWaiting()));
});
self.addEventListener("activate",event=>{
 event.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(key=>key!==CACHE_NAME).map(key=>caches.delete(key)))).then(()=>self.clients.claim()));
});
self.addEventListener("fetch",event=>{
 const request=event.request;
 if(request.method!=="GET")return;
 const url=new URL(request.url);
 if(url.origin!==self.location.origin)return;
 // UID lookups contain player identifiers; never store API responses in the offline cache.
 if(url.pathname.startsWith("/api/")){
  event.respondWith(fetch(request,{cache:"no-store"}));
  return;
 }
 if(request.mode==="navigate"){
  event.respondWith(fetch(request).then(response=>{
   const copy=response.clone();caches.open(CACHE_NAME).then(cache=>cache.put("/index.html",copy));return response;
  }).catch(async()=>await caches.match("/index.html")||await caches.match("/offline.html")));
  return;
 }
 event.respondWith(caches.match(request).then(cached=>cached||fetch(request).then(response=>{
  if(response.ok){const copy=response.clone();caches.open(CACHE_NAME).then(cache=>cache.put(request,copy));}
  return response;
 })));
});
