// MotoContable: guarda la app en el dispositivo para que abra sin internet.
// - Las páginas se piden primero a internet (así siempre llega lo último) y, si
//   no hay conexión, se abre la copia guardada.
// - Las librerías, letras e íconos se sirven de la copia guardada y se
//   actualizan por detrás.
// - Los datos (Supabase) nunca pasan por aquí: los maneja la app.
const VERSION = 'mc-v19';
const NUCLEO = [
  './',
  './index.html',
  './motocontable.webmanifest',
  './img/mc-app-32.png?v=14',
  './img/mc-app-180.png?v=14',
  './img/mc-app-192.png?v=14',
  './img/mc-app-512.png?v=14',
  './img/sid-logo.png',
  'https://cdnjs.cloudflare.com/ajax/libs/Chart.js/4.4.1/chart.umd.js',
  'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.117.2/dist/umd/supabase.js',
  'https://cdnjs.cloudflare.com/ajax/libs/jspdf/2.5.1/jspdf.umd.min.js',
];
const EXTERNOS = /^(https:\/\/(cdnjs\.cloudflare\.com|cdn\.jsdelivr\.net|fonts\.googleapis\.com|fonts\.gstatic\.com))/;

self.addEventListener('install', e => {
  e.waitUntil((async () => {
    const c = await caches.open(VERSION);
    // Una por una: si alguna falla, las demás igual quedan guardadas
    await Promise.all(NUCLEO.map(u => c.add(new Request(u, {mode: EXTERNOS.test(u) ? 'no-cors' : 'same-origin'})).catch(() => {})));
    await self.skipWaiting();
  })());
});

self.addEventListener('activate', e => {
  e.waitUntil((async () => {
    const claves = await caches.keys();
    await Promise.all(claves.filter(k => k !== VERSION).map(k => caches.delete(k)));
    await self.clients.claim();
  })());
});

async function redPrimero(req){
  const c = await caches.open(VERSION);
  try {
    const ctrl = new AbortController(), t = setTimeout(() => ctrl.abort(), 6000);
    const r = await fetch(req, {signal: ctrl.signal});
    clearTimeout(t);
    if(r && r.ok) c.put(req, r.clone()).catch(() => {});
    return r;
  } catch(err){
    const guardada = await c.match(req, {ignoreSearch: true}) || await c.match('./index.html');
    if(guardada) return guardada;
    throw err;
  }
}

async function copiaPrimero(req){
  const c = await caches.open(VERSION);
  const guardada = await c.match(req);
  const nueva = fetch(req).then(r => { if(r && (r.ok || r.type === 'opaque')) c.put(req, r.clone()).catch(() => {}); return r; }).catch(() => null);
  return guardada || (await nueva) || Response.error();
}

self.addEventListener('fetch', e => {
  const req = e.request;
  if(req.method !== 'GET') return;
  const url = new URL(req.url);
  if(/supabase\.co$/.test(url.hostname) || url.protocol !== 'https:' && url.protocol !== 'http:') return;
  if(url.origin === self.location.origin && /\/version\.json$/.test(url.pathname)) return; // siempre a internet: así se sabe si hay versión nueva
  if(req.mode === 'navigate' || (url.origin === self.location.origin && /\.html?$|\/$/.test(url.pathname))){
    e.respondWith(redPrimero(req));
    return;
  }
  if(url.origin === self.location.origin || EXTERNOS.test(req.url)){
    e.respondWith(copiaPrimero(req));
  }
});

// ── Avisos al celular (llegan aunque la app esté cerrada) ──
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch(err){ d = {titulo: 'MotoContable', texto: e.data ? e.data.text() : ''}; }
  const mostrar = () => self.registration.showNotification(d.titulo || 'MotoContable', {
    body: d.texto || '', icon: './img/mc-app-192.png?v=14', badge: './img/mc-badge-96.png',
    tag: d.tag || undefined, renotify: !!d.tag, data: {url: d.url || './'}
  });
  e.waitUntil((async () => {
    // Si la app está abierta y a la vista, el aviso se muestra dentro de la app
    const ventanas = await self.clients.matchAll({type: 'window', includeUncontrolled: true});
    const visibles = ventanas.filter(v => v.visibilityState === 'visible' && v.url.startsWith(self.registration.scope));
    visibles.forEach(v => v.postMessage({tipo: 'aviso', d}));
    // Safari (iPhone y Mac) exige mostrar siempre la notificación; Android y Chrome no, si la app está a la vista
    const safari = /Safari/.test(self.navigator.userAgent) && !/Chrome|Chromium|Android|CriOS/.test(self.navigator.userAgent);
    if(!visibles.length || safari) await mostrar();
  })());
});
// Al tocar el aviso: abre la app (o la trae al frente) en la pantalla que corresponde
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const url = new URL((e.notification.data && e.notification.data.url) || './', self.registration.scope).href;
  e.waitUntil((async () => {
    const ventanas = await self.clients.matchAll({type: 'window', includeUncontrolled: true});
    for(const v of ventanas){
      if(v.url.startsWith(self.registration.scope)){ await v.focus(); v.postMessage({tipo: 'abrir', url}); return; }
    }
    await self.clients.openWindow(url);
  })());
});
