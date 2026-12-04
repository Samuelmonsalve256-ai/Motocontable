// MotoContable: guarda la app en el dispositivo para que abra sin internet.
// - Las páginas se piden primero a internet (así siempre llega lo último) y, si
//   no hay conexión, se abre la copia guardada.
// - Las librerías, letras e íconos se sirven de la copia guardada y se
//   actualizan por detrás.
// - Los datos (Supabase) nunca pasan por aquí: los maneja la app.
const VERSION = 'mc-v1';
const NUCLEO = [
  './',
  './index.html',
  './motocontable.webmanifest',
  './img/mc-app-32.png',
  './img/mc-app-180.png',
  './img/mc-app-192.png',
  './img/mc-app-512.png',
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
  if(req.mode === 'navigate' || (url.origin === self.location.origin && /\.html?$|\/$/.test(url.pathname))){
    e.respondWith(redPrimero(req));
    return;
  }
  if(url.origin === self.location.origin || EXTERNOS.test(req.url)){
    e.respondWith(copiaPrimero(req));
  }
});
