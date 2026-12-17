// ════════════════════════════════════════════════════════════════════════════
// Traspasos · Función de Supabase "tv-secretaria"
// Verifica en el servidor el Face ID / la huella de la secretaria (WebAuthn,
// el mismo estándar de las llaves de acceso de Apple y Google).
//
//   accion "registro_opciones"   → (con su clave) pide un reto para activar Face ID / huella.
//   accion "registro_verificar"  → guarda la llave PÚBLICA del celular.
//   accion "confirmar_opciones"  → pide un reto atado a UN pago y UNA decisión.
//   accion "confirmar_verificar" → comprueba la firma del celular y sella el pago.
//
// Notificaciones (FASE 24), todas por el sistema de Traspasos:
//   accion "push_clave"          → llave pública para activar notificaciones.
//   accion "push_prueba"         → (ella) notificación de prueba.
//   accion "dueno_prueba"        → (tú, con tu sesión) notificación de prueba.
//   accion "avisar_pago"         → (tú) le avisa a ella que hay un pago por confirmar
//                                  o se lo recuerda (máximo cada 30 minutos).
//   accion "avisar_respuesta"    → (ella) te avisa que confirmó o que no lo recibió.
//   accion "avisar_recuperacion" → (ella) te avisa que olvidó su clave.
//   accion "diario"              → recordatorio de las 6:00 p. m. (lo llama pg_cron).
//   accion "resumen"             → resumen de la mañana de Traspasos (pg_cron, cada hora).
//   accion "resumen_prueba"      → (tú) te envía tu resumen ahora mismo.
//   accion "llegada"             → llegó un vehículo de MotoContable (lo llama la base de datos).
//
// Seguridad:
//   • La llave privada nunca sale del celular; el celular solo firma si Face ID
//     o la huella son correctos (se exige "verificación de usuario").
//   • Cada reto sirve UNA sola vez, dura 5 minutos y queda atado al enlace de
//     ella, al pago y a la decisión: una firma no se puede reutilizar.
//   • Se comprueba el sitio (origen y rpId), la firma y el contador del celular.
//   • Solo esta función (con la llave de servicio) puede sellar un pago con
//     Face ID / huella; la app no puede hacerlo por su cuenta.
// Instalación: supabase/LEEME.md → FASE 23, 24 y 25.
// ════════════════════════════════════════════════════════════════════════════

import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import webpush from "npm:web-push@3.6.7";

const URL_SB = Deno.env.get("SUPABASE_URL") ?? "";
const LLAVE_SERVICIO = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
// Sitios desde donde se puede usar (separados por coma). Por defecto, GitHub Pages.
const ORIGENES = (Deno.env.get("TV_ORIGENES") ?? "https://samuelmonsalve256-ai.github.io")
  .split(",").map((s) => s.trim().replace(/\/+$/, "")).filter(Boolean);

const CORS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
function responder(datos: unknown, estado = 200): Response {
  return new Response(JSON.stringify(datos), { status: estado, headers: { ...CORS, "Content-Type": "application/json" } });
}

// ── Utilidades ───────────────────────────────────────────────────────────────
function b64u(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
function desdeB64u(txt: string): Uint8Array {
  if (typeof txt !== "string" || !/^[A-Za-z0-9_-]*={0,2}$/.test(txt)) throw new Error("base64");
  const s = txt.replace(/-/g, "+").replace(/_/g, "/").replace(/=+$/, "");
  const bin = atob(s + "===".slice((s.length + 3) % 4));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
async function sha256(d: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", d as BufferSource));
}
function iguales(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let x = 0;
  for (let i = 0; i < a.length; i++) x |= a[i] ^ b[i];
  return x === 0;
}
function unir(a: Uint8Array, b: Uint8Array): Uint8Array {
  const o = new Uint8Array(a.length + b.length);
  o.set(a); o.set(b, a.length);
  return o;
}

// CBOR mínimo (lo necesario para leer la llave pública del celular)
function cborFin(datos: Uint8Array): { valor: unknown; fin: number } {
  let i = 0;
  const vista = new DataView(datos.buffer, datos.byteOffset, datos.byteLength);
  const largo = (info: number): number => {
    if (info < 24) return info;
    if (info === 24) return datos[i++];
    if (info === 25) { const v = vista.getUint16(i); i += 2; return v; }
    if (info === 26) { const v = vista.getUint32(i); i += 4; return v; }
    if (info === 27) { const v = Number(vista.getBigUint64(i)); i += 8; return v; }
    throw new Error("cbor");
  };
  const leer = (prof: number): unknown => {
    if (prof > 16 || i >= datos.length) throw new Error("cbor");
    const b = datos[i++], tipo = b >> 5, info = b & 31;
    switch (tipo) {
      case 0: return largo(info);
      case 1: return -1 - largo(info);
      case 2: { const n = largo(info); if (i + n > datos.length) throw new Error("cbor"); const v = datos.slice(i, i + n); i += n; return v; }
      case 3: { const n = largo(info); if (i + n > datos.length) throw new Error("cbor"); const v = new TextDecoder().decode(datos.slice(i, i + n)); i += n; return v; }
      case 4: { const n = largo(info); const a: unknown[] = []; for (let k = 0; k < n; k++) a.push(leer(prof + 1)); return a; }
      case 5: { const n = largo(info); const m = new Map<unknown, unknown>(); for (let k = 0; k < n; k++) { const c = leer(prof + 1); m.set(c, leer(prof + 1)); } return m; }
      case 7: if (info === 20) return false; if (info === 21) return true; if (info === 22) return null; throw new Error("cbor");
      default: throw new Error("cbor");
    }
  };
  const valor = leer(0);
  return { valor, fin: i };
}
const cbor = (d: Uint8Array): unknown => cborFin(d).valor;

type DatosAut = { rpIdHash: Uint8Array; flags: number; contador: number; credId?: Uint8Array; cose?: Uint8Array };
function leerAuthData(a: Uint8Array): DatosAut {
  if (a.length < 37) throw new Error("authData");
  const v = new DataView(a.buffer, a.byteOffset, a.byteLength);
  const r: DatosAut = { rpIdHash: a.slice(0, 32), flags: a[32], contador: v.getUint32(33) };
  if (r.flags & 0x40) {
    if (a.length < 55) throw new Error("authData");
    const n = v.getUint16(53);
    r.credId = a.slice(55, 55 + n);
    const resto = a.slice(55 + n);
    r.cose = resto.slice(0, cborFin(resto).fin);
  }
  return r;
}

// Llave COSE del celular → JWK (ES256 o RS256)
function coseAJwk(cose: Uint8Array): { jwk: JsonWebKey; alg: number } {
  const m = cbor(cose) as Map<number, unknown>;
  const kty = m.get(1), alg = m.get(3);
  if (kty === 2 && alg === -7 && m.get(-1) === 1) {
    const x = m.get(-2) as Uint8Array, y = m.get(-3) as Uint8Array;
    if (!(x instanceof Uint8Array) || !(y instanceof Uint8Array) || x.length !== 32 || y.length !== 32) throw new Error("llave");
    return { jwk: { kty: "EC", crv: "P-256", x: b64u(x), y: b64u(y) }, alg: -7 };
  }
  if (kty === 3 && alg === -257) {
    const n = m.get(-1) as Uint8Array, e = m.get(-2) as Uint8Array;
    if (!(n instanceof Uint8Array) || !(e instanceof Uint8Array) || n.length < 256) throw new Error("llave");
    return { jwk: { kty: "RSA", n: b64u(n), e: b64u(e) }, alg: -257 };
  }
  throw new Error("tipo de llave no soportado");
}

async function importar(jwk: JsonWebKey, alg: number): Promise<CryptoKey> {
  return alg === -7
    ? await crypto.subtle.importKey("jwk", { ...jwk, ext: true }, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"])
    : await crypto.subtle.importKey("jwk", { ...jwk, alg: "RS256", ext: true }, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
}

// Firma ECDSA en formato DER → r||s de 64 bytes (lo que pide WebCrypto)
function derACrudo(der: Uint8Array): Uint8Array {
  let i = 0;
  const largo = () => { let n = der[i++]; if (n & 0x80) { const k = n & 0x7f; n = 0; for (let j = 0; j < k; j++) n = (n << 8) | der[i++]; } return n; };
  if (der[i++] !== 0x30) throw new Error("firma");
  largo();
  const entero = () => {
    if (der[i++] !== 0x02) throw new Error("firma");
    const n = largo(); let v = der.slice(i, i + n); i += n;
    while (v.length > 32 && v[0] === 0) v = v.slice(1);
    if (v.length > 32) throw new Error("firma");
    const o = new Uint8Array(32); o.set(v, 32 - v.length); return o;
  };
  return unir(entero(), entero());
}

// Comprueba clientDataJSON: tipo, origen permitido; devuelve el reto y el rpId
function leerClientData(txt64: string, tipo: string): { reto: string; rpId: string; bytes: Uint8Array } {
  const bytes = desdeB64u(txt64);
  const cd = JSON.parse(new TextDecoder().decode(bytes));
  if (cd.type !== tipo) throw new Error("tipo");
  const origen = String(cd.origin || "").replace(/\/+$/, "");
  if (!ORIGENES.includes(origen)) throw new Error("origen");
  if (cd.crossOrigin === true) throw new Error("origen");
  return { reto: String(cd.challenge || ""), rpId: new URL(origen).hostname, bytes };
}

function rpIdDe(req: Request): string | null {
  const o = (req.headers.get("origin") || "").replace(/\/+$/, "");
  return ORIGENES.includes(o) ? new URL(o).hostname : null;
}

// ── Notificaciones ───────────────────────────────────────────────────────────
type Sub = { endpoint: string; p256dh: string; auth: string };
type Aviso = { titulo: string; texto: string; url: string; tag: string };
// deno-lint-ignore no-explicit-any
type Rpc = (fn: string, args: Record<string, unknown>) => Promise<any>;

function pesos(n: unknown): string {
  return "$" + String(Math.round(Number(n) || 0)).replace(/\B(?=(\d{3})+(?!\d))/g, ".");
}
function plural(n: number, uno: string, varios: string): string {
  return n === 1 ? uno : varios;
}

let vapidListo = "";
async function prepararVapid(rpc: Rpc): Promise<string> {
  if (vapidListo) return vapidListo;
  let k = await rpc("tv_srv_vapid", {});
  if (!k?.publica || !k?.privada) {
    const n = webpush.generateVAPIDKeys();
    await rpc("tv_srv_vapid_guardar", { p_publica: n.publicKey, p_privada: n.privateKey });
    k = await rpc("tv_srv_vapid", {});
  }
  webpush.setVapidDetails("mailto:avisos@motocontable.app", k.publica, k.privada);
  vapidListo = k.publica;
  return vapidListo;
}

// Envía a varios celulares; borra los que ya no aceptan avisos. Devuelve cuántos llegaron.
async function enviar(rpc: Rpc, subs: Sub[], aviso: Aviso): Promise<number> {
  if (!subs?.length) return 0;
  await prepararVapid(rpc);
  let ok = 0;
  await Promise.all(subs.map(async (s) => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
        JSON.stringify(aviso), { TTL: 12 * 3600, urgency: "high" });
      ok++;
    } catch (e) {
      const cod = (e as { statusCode?: number }).statusCode;
      if (cod === 404 || cod === 410) await rpc("tv_srv_sub_borrar", { p_endpoint: s.endpoint });
      else console.error("tv-secretaria push:", cod ?? (e instanceof Error ? e.message : e));
    }
  }));
  return ok;
}

// A ti: ella respondió un pago (una sola vez por pago y respuesta)
async function avisarRespuesta(rpc: Rpc, tramId: string, pagoId: string): Promise<number> {
  const p = await rpc("tv_srv_pago", { p_pago: pagoId });
  if (!p || p.tramitador_id !== tramId) return 0;
  if (p.estado !== "confirmado" && p.estado !== "no_recibido") return 0;
  if (!p.respondido_en || Date.now() - new Date(p.respondido_en).getTime() > 15 * 60000) return 0;
  const subs = await rpc("tv_srv_subs_dueno", { p_user: p.user_id });
  if (!subs?.length) return 0;
  if (!(await rpc("tv_srv_una_vez", { p_clave: "tva-" + p.id + "-" + p.estado, p_minutos: null }))) return 0;
  const nombre = p.nombre || "Tu secretaria";
  const placa = p.placa ? p.placa : (p.concepto || "Pago");
  const aviso: Aviso = p.estado === "confirmado"
    ? {
      titulo: "✅ " + nombre + " confirmó " + pesos(p.monto),
      texto: placa + (p.recibo ? " · Recibo N.º " + String(p.recibo).padStart(4, "0") : "") +
        (p.metodo === "biometria" ? " · con Face ID / huella" : " · con su clave"),
      url: "traspasos.html#ir=pagos", tag: "tv-resp-" + p.id,
    }
    : {
      titulo: "⚠️ " + nombre + " dice que NO recibió " + pesos(p.monto),
      texto: placa + (p.respuesta_nota ? " · “" + String(p.respuesta_nota).slice(0, 80) + "”" : "") + " · Toca para revisar",
      url: "traspasos.html#ir=pagos", tag: "tv-resp-" + p.id,
    };
  return await enviar(rpc, subs, aviso);
}

// Resumen de la mañana (null si no hay nada que contar)
// deno-lint-ignore no-explicit-any
function avisoResumen(r: any, hora: number): Aviso | null {
  const n = (x: unknown) => Number(x) || 0;
  const lineas: string[] = [];
  const top = (r.top ?? []).join(", ");
  if (n(r.urgentes)) lineas.push("🔥 " + n(r.urgentes) + " con 30 días o más" + (top ? ": " + top + (n(r.urgentes) > 3 ? "…" : "") : ""));
  if (n(r.alerta)) lineas.push("⏳ " + n(r.alerta) + " entre 15 y 29 días");
  for (const v of (r.vuelven ?? []).slice(0, 2)) lineas.push("⏰ Hoy vuelve " + v.placa + (v.motivo ? " (" + v.motivo + ")" : ""));
  if (n(r.borradores)) lineas.push("📥 " + n(r.borradores) + " " + plural(n(r.borradores), "vehículo", "vehículos") + " de MotoContable por confirmar");
  if (n(r.pagos)) lineas.push("💵 " + n(r.pagos) + " " + plural(n(r.pagos), "pago", "pagos") + " en efectivo sin confirmar");
  if (!lineas.length && !n(r.pendientes)) return null;
  if (!lineas.length) lineas.push("✅ Ninguno atrasado. ¡Vas al día!");
  const saludo = hora < 12 ? "☀️ Buenos días" : hora < 19 ? "Buenas tardes" : "Buenas noches";
  return {
    titulo: saludo + (r.nombre ? ", " + r.nombre : "") + " · " + n(r.pendientes) + " " + plural(n(r.pendientes), "trámite pendiente", "trámites pendientes"),
    texto: lineas.join("\n"), url: "traspasos.html#ir=hoy", tag: "tv-resumen",
  };
}

// ── Servidor ─────────────────────────────────────────────────────────────────
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return responder({ ok: false, error: "metodo" }, 405);
  if (!URL_SB || !LLAVE_SERVICIO) return responder({ ok: false, error: "config" }, 500);
  // deno-lint-ignore no-explicit-any
  let b: any;
  try { b = await req.json(); } catch { return responder({ ok: false, error: "datos" }, 400); }
  const token = typeof b?.token === "string" ? b.token.slice(0, 100) : "";
  const sinToken = ["push_clave", "dueno_prueba", "avisar_pago", "diario", "resumen", "resumen_prueba", "llegada"];
  if (!sinToken.includes(b?.accion) && token.length < 32) return responder({ ok: false, error: "inactivo" });
  const admin = createClient(URL_SB, LLAVE_SERVICIO, { auth: { persistSession: false, autoRefreshToken: false } });
  const rpc = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await admin.rpc(fn, args);
    if (error) throw new Error("bd: " + error.message);
    return data;
  };

  // Tu sesión (para las acciones del dueño)
  const usuario = async (): Promise<string | null> => {
    const jwt = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
    if (!jwt) return null;
    const { data, error } = await admin.auth.getUser(jwt);
    return error || !data?.user ? null : data.user.id;
  };

  try {
    switch (b.accion) {
      case "push_clave":
        return responder({ ok: true, clave: await prepararVapid(rpc) });

      case "push_prueba": {
        const t = await rpc("tv_srv_tram", { p_token: token });
        if (!t) return responder({ ok: false, error: "inactivo" });
        if (!(await rpc("tv_srv_una_vez", { p_clave: "tvp-" + t.id, p_minutos: 1 }))) return responder({ ok: true, enviados: 0 });
        const n = await enviar(rpc, await rpc("tv_srv_subs_tram", { p_tram: t.id }), {
          titulo: "🔔 Notificaciones activadas",
          texto: "Aquí te avisaremos cuando " + (t.dueno || "te") + (t.dueno ? " te" : "") + " entregue un pago para confirmar.",
          url: "secretaria.html#t=" + t.token, tag: "tv-prueba",
        });
        return responder({ ok: true, enviados: n });
      }

      case "dueno_prueba": {
        const u = await usuario();
        if (!u) return responder({ ok: false, error: "sesion" }, 401);
        if (!(await rpc("tv_srv_una_vez", { p_clave: "tvpd-" + u, p_minutos: 1 }))) return responder({ ok: true, enviados: 0 });
        const n = await enviar(rpc, await rpc("tv_srv_subs_dueno", { p_user: u }), {
          titulo: "🔔 Notificaciones de Traspasos activadas",
          texto: "Aquí te avisaremos cuando tu secretaria confirme un pago.",
          url: "traspasos.html#ir=pagos", tag: "tv-prueba",
        });
        return responder({ ok: true, enviados: n });
      }

      case "avisar_pago": {
        const u = await usuario();
        if (!u) return responder({ ok: false, error: "sesion" }, 401);
        const p = await rpc("tv_srv_pago", { p_pago: String(b.pago ?? "") });
        if (!p || p.user_id !== u) return responder({ ok: false, error: "pago" });
        if (p.estado !== "pendiente" || !p.activo) return responder({ ok: false, error: "estado" });
        const subs = await rpc("tv_srv_subs_tram", { p_tram: p.tramitador_id });
        if (!subs?.length) return responder({ ok: true, enviados: 0, sin_celular: true });
        const rec = b.recordatorio === true;
        const libre = await rpc("tv_srv_una_vez", { p_clave: (rec ? "tvr-" : "tvn-") + p.id, p_minutos: rec ? 30 : null });
        if (!libre) return responder({ ok: false, error: "espera" });
        const que = p.tipo === "devolucion" ? "Devolución" : "Pago";
        const n = await enviar(rpc, subs, {
          titulo: (rec ? "⏰ Recordatorio: confirma " : "💵 " + que + " por confirmar: ") + pesos(p.monto),
          texto: [p.concepto || "Traspaso", p.placa].filter(Boolean).join(" · ") +
            (p.dueno ? " · De " + p.dueno : "") + " · Toca para confirmar",
          url: "secretaria.html#t=" + p.token + "&p=" + p.id, tag: "tv-pago-" + p.id,
        });
        return responder({ ok: true, enviados: n, sin_celular: n === 0 });
      }

      case "avisar_respuesta": {
        const t = await rpc("tv_srv_tram", { p_token: token });
        if (!t) return responder({ ok: false, error: "inactivo" });
        const n = await avisarRespuesta(rpc, t.id, String(b.pago ?? ""));
        return responder({ ok: true, enviados: n });
      }

      case "avisar_recuperacion": {
        const t = await rpc("tv_srv_tram", { p_token: token });
        if (!t) return responder({ ok: false, error: "inactivo" });
        if (!t.recuperacion_pedida_en || Date.now() - new Date(t.recuperacion_pedida_en).getTime() > 30 * 60000) {
          return responder({ ok: true, enviados: 0 });
        }
        const subs = await rpc("tv_srv_subs_dueno", { p_user: t.user_id });
        if (!subs?.length || !(await rpc("tv_srv_una_vez", { p_clave: "tvk-" + t.id, p_minutos: 720 }))) {
          return responder({ ok: true, enviados: 0 });
        }
        const n = await enviar(rpc, subs, {
          titulo: "🔑 " + (t.nombre || "Tu secretaria") + " olvidó su clave",
          texto: "Entra a Traspasos → Pagos para permitirle crear una nueva.",
          url: "traspasos.html#ir=pagos", tag: "tv-clave-" + t.id,
        });
        return responder({ ok: true, enviados: n });
      }

      case "resumen": {
        const d = await rpc("tv_srv_resumenes", { p_secreto: String(b.secreto ?? "") });
        if (!d?.ok) return responder({ ok: false, error: "secreto" }, 403);
        let n = 0;
        for (const r of d.lista ?? []) {
          const aviso = avisoResumen(r, Number(d.hora));
          if (!aviso) continue;
          if (!(await rpc("tv_srv_una_vez", { p_clave: "tvm-" + r.user_id + "-" + d.hoy, p_minutos: null }))) continue;
          n += await enviar(rpc, await rpc("tv_srv_subs_dueno", { p_user: r.user_id }), aviso);
        }
        return responder({ ok: true, enviados: n });
      }

      case "resumen_prueba": {
        const u = await usuario();
        if (!u) return responder({ ok: false, error: "sesion" }, 401);
        if (!(await rpc("tv_srv_una_vez", { p_clave: "tvmp-" + u, p_minutos: 1 }))) return responder({ ok: true, enviados: 0, error: "espera" });
        const r = await rpc("tv_srv_resumen_uno", { p_user: u });
        const hora = Number(new Intl.DateTimeFormat("en-US", { timeZone: "America/Bogota", hour: "numeric", hourCycle: "h23" }).format(new Date()));
        const aviso = avisoResumen(r, hora) ?? { titulo: "✅ Todo al día", texto: "No tienes trámites pendientes.", url: "traspasos.html#ir=hoy", tag: "tv-resumen" };
        return responder({ ok: true, enviados: await enviar(rpc, await rpc("tv_srv_subs_dueno", { p_user: u }), aviso) });
      }

      case "llegada": {
        const userId = String(b.user_id ?? ""), id = String(b.id ?? "").slice(0, 200);
        const r = await rpc("tv_srv_llegada", { p_secreto: String(b.secreto ?? ""), p_user: userId, p_id: id });
        if (!r?.ok) return responder({ ok: false, error: "secreto" }, 403);
        if (!r.data || r.llegadas === false) return responder({ ok: true, enviados: 0 });
        if (!(await rpc("tv_srv_una_vez", { p_clave: "tvb-" + userId + "-" + id, p_minutos: 720 }))) return responder({ ok: true, enviados: 0 });
        const v = r.data;
        const placa = String(v.placa ?? "").toUpperCase();
        const veh = [v.nombre, v.modelo].filter(Boolean).join(" ");
        const n = await enviar(rpc, await rpc("tv_srv_subs_dueno", { p_user: userId }), {
          titulo: "📥 Llegó un vehículo para traspaso" + (placa ? ": " + placa : ""),
          texto: [veh, v.vendedor ? "Vendedor: " + v.vendedor : ""].filter(Boolean).join(" · ") + (veh || v.vendedor ? " · " : "") + "Toca para crear el trámite",
          url: "traspasos.html#ir=motocontable", tag: "tv-llegada-" + id,
        });
        return responder({ ok: true, enviados: n });
      }

      case "diario": {
        const d = await rpc("tv_srv_diario", { p_secreto: String(b.secreto ?? "") });
        if (!d?.ok) return responder({ ok: false, error: "secreto" }, 403);
        let a = 0, b2 = 0;
        for (const e of d.ellas ?? []) {
          if (!(await rpc("tv_srv_una_vez", { p_clave: "tvd-" + e.id + "-" + d.hoy, p_minutos: null }))) continue;
          const n = Number(e.n);
          a += await enviar(rpc, await rpc("tv_srv_subs_tram", { p_tram: e.id }), {
            titulo: "⏰ Tienes " + n + " " + plural(n, "pago", "pagos") + " por confirmar",
            texto: "Total " + pesos(e.total) + (e.dueno ? " · De " + e.dueno : "") + " · Toca para revisar",
            url: "secretaria.html#t=" + e.token, tag: "tv-diario",
          });
        }
        for (const e of d.duenos ?? []) {
          if (!(await rpc("tv_srv_una_vez", { p_clave: "tvdd-" + e.user_id + "-" + d.hoy, p_minutos: null }))) continue;
          const n = Number(e.n);
          b2 += await enviar(rpc, await rpc("tv_srv_subs_dueno", { p_user: e.user_id }), {
            titulo: "⏳ " + (e.nombre || "Tu secretaria") + " tiene " + n + " " + plural(n, "pago", "pagos") + " sin confirmar",
            texto: plural(n, "Lleva", "Llevan") + " más de 2 días · Total " + pesos(e.total) + " · Toca para recordarle",
            url: "traspasos.html#ir=pagos", tag: "tv-diario",
          });
        }
        return responder({ ok: true, a_ellas: a, a_ti: b2 });
      }

      case "registro_opciones": {
        const rpId = rpIdDe(req);
        if (!rpId) return responder({ ok: false, error: "origen" });
        const r = await rpc("tv_srv_reto_registro", { p_token: token, p_clave: String(b.clave ?? "").slice(0, 12) });
        if (!r?.ok) return responder(r);
        return responder({
          ok: true,
          opciones: {
            challenge: r.reto,
            rp: { name: "Traspasos", id: rpId },
            user: { id: b64u(new TextEncoder().encode(r.tramitador_id)), name: r.nombre, displayName: r.nombre },
            pubKeyCredParams: [{ type: "public-key", alg: -7 }, { type: "public-key", alg: -257 }],
            authenticatorSelection: { authenticatorAttachment: "platform", residentKey: "preferred", userVerification: "required" },
            excludeCredentials: (r.excluir ?? []).map((id: string) => ({ type: "public-key", id })),
            attestation: "none",
            timeout: 120000,
          },
        });
      }

      case "registro_verificar": {
        const c = b.credencial ?? {};
        const cd = leerClientData(c.response?.clientDataJSON, "webauthn.create");
        const reto = await rpc("tv_srv_tomar_reto", { p_token: token, p_reto: cd.reto });
        if (!reto?.ok || reto.tipo !== "registro") return responder({ ok: false, error: "reto" });
        const att = cbor(desdeB64u(c.response?.attestationObject)) as Map<string, unknown>;
        const authData = att.get("authData");
        if (!(authData instanceof Uint8Array)) throw new Error("authData");
        const ad = leerAuthData(authData);
        if (!iguales(ad.rpIdHash, await sha256(new TextEncoder().encode(cd.rpId)))) return responder({ ok: false, error: "origen" });
        if (!(ad.flags & 0x01) || !(ad.flags & 0x04)) return responder({ ok: false, error: "sin_verificacion" });
        if (!ad.credId || !ad.cose) throw new Error("sin credencial");
        const idCred = b64u(ad.credId);
        if (idCred !== String(c.rawId ?? c.id ?? "").replace(/=+$/, "")) throw new Error("credencial");
        const { jwk, alg } = coseAJwk(ad.cose);
        await importar(jwk, alg); // comprueba que la llave sea válida
        const r = await rpc("tv_srv_guardar_llave", {
          p_tram: reto.tramitador_id, p_credencial: idCred, p_llave: jwk, p_alg: alg,
          p_contador: ad.contador, p_dispositivo: String(b.dispositivo ?? "").slice(0, 80),
        });
        return responder(r);
      }

      case "confirmar_opciones": {
        const rpId = rpIdDe(req);
        if (!rpId) return responder({ ok: false, error: "origen" });
        const r = await rpc("tv_srv_reto_confirmar", { p_token: token, p_pago: String(b.pago ?? ""), p_decision: String(b.decision ?? "") });
        if (!r?.ok) return responder(r);
        return responder({
          ok: true,
          opciones: {
            challenge: r.reto, rpId, userVerification: "required", timeout: 120000,
            allowCredentials: (r.credenciales ?? []).map((id: string) => ({ type: "public-key", id })),
          },
        });
      }

      case "confirmar_verificar": {
        const c = b.credencial ?? {};
        const cd = leerClientData(c.response?.clientDataJSON, "webauthn.get");
        const reto = await rpc("tv_srv_tomar_reto", { p_token: token, p_reto: cd.reto });
        if (!reto?.ok || reto.tipo !== "confirmar") return responder({ ok: false, error: "reto" });
        const idCred = String(c.rawId ?? c.id ?? "").replace(/=+$/, "");
        const llave = await rpc("tv_srv_llave", { p_tram: reto.tramitador_id, p_credencial: idCred });
        if (!llave) return responder({ ok: false, error: "llave" });
        const authData = desdeB64u(c.response?.authenticatorData);
        const ad = leerAuthData(authData);
        if (!iguales(ad.rpIdHash, await sha256(new TextEncoder().encode(cd.rpId)))) return responder({ ok: false, error: "origen" });
        if (!(ad.flags & 0x01) || !(ad.flags & 0x04)) return responder({ ok: false, error: "sin_verificacion" });
        const firmado = unir(authData, await sha256(cd.bytes));
        let firma = desdeB64u(c.response?.signature);
        if (llave.alg === -7) firma = derACrudo(firma);
        const k = await importar(llave.llave, llave.alg);
        const ok = llave.alg === -7
          ? await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, k, firma as BufferSource, firmado as BufferSource)
          : await crypto.subtle.verify({ name: "RSASSA-PKCS1-v1_5" }, k, firma as BufferSource, firmado as BufferSource);
        if (!ok) return responder({ ok: false, error: "firma" });
        const r = await rpc("tv_srv_confirmar", {
          p_tram: reto.tramitador_id, p_pago: reto.pago_id, p_decision: reto.decision,
          p_nota: String(b.nota ?? "").slice(0, 500), p_credencial: idCred, p_contador: ad.contador,
          p_navegador: String(b.navegador ?? "").slice(0, 300),
        });
        if (r?.ok) {
          try { await avisarRespuesta(rpc, reto.tramitador_id, reto.pago_id); } catch (e) { console.error("tv-secretaria aviso:", e); }
        }
        return responder(r);
      }

      default:
        return responder({ ok: false, error: "accion" }, 400);
    }
  } catch (e) {
    const m = e instanceof Error ? e.message : String(e);
    console.error("tv-secretaria:", m);
    if (m.startsWith("bd:")) return responder({ ok: false, error: "servidor" }, 500);
    return responder({ ok: false, error: m === "origen" ? "origen" : "datos" }, 400);
  }
});
