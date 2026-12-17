// ════════════════════════════════════════════════════════════════════════════
// Traspasos · notificaciones (aparte de MotoContable)
// Lo usan dos páginas, cada una con su propio registro:
//   • traspasos.html  → tus avisos (ella confirmó, no lo recibió, olvidó la clave…)
//   • secretaria.html → los avisos de ella (pago nuevo por confirmar, recordatorios)
// También guarda una copia de la página para que abra aunque falle el internet.
// ════════════════════════════════════════════════════════════════════════════
const VERSION = 'tv-avisos-v2';
const ES_DUENO = /traspasos\.html$/.test(self.registration.scope);
const PAGINA = ES_DUENO ? './traspasos.html' : './secretaria.html';
const ICONO = ES_DUENO ? './img/tv-app-192.png?v=2' : './img/tv-sec-192.png';
const EXTERNOS = /^https:\/\/(cdnjs\.cloudflare\.com|cdn\.jsdelivr\.net|fonts\.googleapis\.com|fonts\.gstatic\.com)\//;

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil((async () => {
  const claves = await caches.keys();
  await Promise.all(claves.filter(k => k.startsWith('tv-avisos-') && k !== VERSION).map(k => caches.delete(k)));
  await self.clients.claim();
})()));

// Página: primero internet (siempre la versión nueva); sin internet, la última copia.
self.addEventListener('fetch', e => {
  const req = e.request;
  if(req.method !== 'GET') return;
  const url = new URL(req.url);
  if(/supabase\.co$/.test(url.hostname)) return;
  if(req.mode === 'navigate'){
    e.respondWith((async () => {
      const c = await caches.open(VERSION);
      try {
        const r = await fetch(req);
        if(r && r.ok) c.put(new URL(PAGINA, self.registration.scope).href, r.clone()).catch(() => {});
        return r;
      } catch(x){
        return (await c.match(new URL(PAGINA, self.registration.scope).href)) || Response.error();
      }
    })());
    return;
  }
  if(EXTERNOS.test(req.url)){
    e.respondWith((async () => {
      const c = await caches.open(VERSION);
      const guardada = await c.match(req);
      const nueva = fetch(req).then(r => { if(r && (r.ok || r.type === 'opaque')) c.put(req, r.clone()).catch(() => {}); return r; }).catch(() => null);
      return guardada || (await nueva) || Response.error();
    })());
  }
});

// ── Avisos (llegan aunque la página esté cerrada) ──
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch(x){ d = {texto: e.data ? e.data.text() : ''}; }
  const url = new URL(d.url || PAGINA, self.registration.scope).href;
  e.waitUntil(self.registration.showNotification(d.titulo || (ES_DUENO ? 'Traspasos' : 'Mis pagos'), {
    body: d.texto || '', icon: ICONO, badge: ICONO, tag: d.tag || undefined, renotify: !!d.tag,
    data: {url}, timestamp: Date.now()
  }));
});

self.addEventListener('notificationclick', e => {
  e.notification.close();
  const url = (e.notification.data && e.notification.data.url) || new URL(PAGINA, self.registration.scope).href;
  e.waitUntil((async () => {
    const ventanas = await self.clients.matchAll({type: 'window', includeUncontrolled: true});
    const base = url.split('#')[0];
    for(const v of ventanas){
      if(v.url.split('#')[0] === base){
        v.postMessage({tipo: 'abrir', url});
        try { await v.focus(); } catch(x){}
        return;
      }
    }
    await self.clients.openWindow(url);
  })());
});
