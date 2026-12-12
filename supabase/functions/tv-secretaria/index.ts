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
// Seguridad:
//   • La llave privada nunca sale del celular; el celular solo firma si Face ID
//     o la huella son correctos (se exige "verificación de usuario").
//   • Cada reto sirve UNA sola vez, dura 5 minutos y queda atado al enlace de
//     ella, al pago y a la decisión: una firma no se puede reutilizar.
//   • Se comprueba el sitio (origen y rpId), la firma y el contador del celular.
//   • Solo esta función (con la llave de servicio) puede sellar un pago con
//     Face ID / huella; la app no puede hacerlo por su cuenta.
// Instalación: supabase/LEEME.md → FASE 23.
// ════════════════════════════════════════════════════════════════════════════

import { createClient } from "npm:@supabase/supabase-js@2.45.4";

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

// ── Servidor ─────────────────────────────────────────────────────────────────
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return responder({ ok: false, error: "metodo" }, 405);
  if (!URL_SB || !LLAVE_SERVICIO) return responder({ ok: false, error: "config" }, 500);
  // deno-lint-ignore no-explicit-any
  let b: any;
  try { b = await req.json(); } catch { return responder({ ok: false, error: "datos" }, 400); }
  const token = typeof b?.token === "string" ? b.token.slice(0, 100) : "";
  if (token.length < 32) return responder({ ok: false, error: "inactivo" });
  const admin = createClient(URL_SB, LLAVE_SERVICIO, { auth: { persistSession: false, autoRefreshToken: false } });
  const rpc = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await admin.rpc(fn, args);
    if (error) throw new Error("bd: " + error.message);
    return data;
  };

  try {
    switch (b.accion) {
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
