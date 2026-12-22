// ════════════════════════════════════════════════════════════════════════════
// MotoContable · Función de Supabase "mc-push"
// Envía notificaciones al celular (aunque la app esté cerrada).
//
//   tipo "clave"      → la llave pública para que el celular se suscriba.
//   tipo "prueba"     → aviso de prueba a tus propios celulares.
//   tipo "entrada"    → (ayudante) avisa al dueño que entró a la app.
//                        Máximo un aviso cada 20 minutos por persona.
//   tipo "solicitud"  → (ayudante) avisa al dueño que pidió aprobar algo.
//   tipo "respuesta"  → (dueño) avisa al ayudante que su solicitud fue respondida.
//   tipo "novedad"    → (dueño) la app tiene algo nuevo: avisa una vez a su equipo.
//   tipo "mensaje"    → (dueño) escribió un mensaje para su equipo: avisa una vez a cada persona.
//   tipo "inventario" → (dueño) entró o salió un vehículo del inventario: avisa a su equipo.
//                        Se comprueba en la nube que el cambio es real y reciente (24 h),
//                        y cada vehículo se avisa una sola vez por entrada y por salida.
//
// Los avisos esperan hasta 2 días: si el celular está apagado o sin señal, llegan al prenderlo.
//
// Seguridad: solo responde a usuarios con sesión iniciada; cada aviso se
// comprueba contra la base de datos (quién es, de qué equipo, si la solicitud
// existe y es reciente) y se envía una sola vez. Las llaves de envío las crea
// esta función la primera vez y quedan guardadas donde nadie de la app las lee.
// Instalación: supabase/LEEME.md → FASE 17.
// ════════════════════════════════════════════════════════════════════════════

import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import webpush from "npm:web-push@3.6.7";

const URL_SB = Deno.env.get("SUPABASE_URL") ?? "";
const LLAVE_SERVICIO = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const LLAVE_ANON = Deno.env.get("SUPABASE_ANON_KEY") ?? "";

const CORS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
function responder(datos: unknown, estado = 200): Response {
  return new Response(JSON.stringify(datos), { status: estado, headers: { ...CORS, "Content-Type": "application/json" } });
}
const pesos = (n: unknown) => "$" + Math.round(Number(n) || 0).toLocaleString("es-CO");

// deno-lint-ignore no-explicit-any
type Cliente = any;

async function llaves(admin: Cliente): Promise<{ publica: string; privada: string }> {
  const leer = async () => {
    const { data } = await admin.from("mc_push_config").select("clave,valor").in("clave", ["vapid_publica", "vapid_privada"]);
    const m: Record<string, string> = {};
    (data ?? []).forEach((r: { clave: string; valor: string }) => (m[r.clave] = r.valor));
    return m;
  };
  let m = await leer();
  if (!m.vapid_publica || !m.vapid_privada) {
    const k = webpush.generateVAPIDKeys();
    // Si otra llamada las creó al mismo tiempo, se quedan las primeras
    await admin.from("mc_push_config").upsert([{ clave: "vapid_publica", valor: k.publicKey }, { clave: "vapid_privada", valor: k.privateKey }], { onConflict: "clave", ignoreDuplicates: true });
    m = await leer();
  }
  return { publica: m.vapid_publica, privada: m.vapid_privada };
}

// true solo la primera vez (o si pasó la ventana de minutos)
async function unaVez(admin: Cliente, clave: string, ventanaMin: number | null): Promise<boolean> {
  const { data } = await admin.from("mc_push_log").select("enviado").eq("clave", clave).maybeSingle();
  if (data) {
    if (ventanaMin === null) return false;
    if (Date.now() - new Date(data.enviado).getTime() < ventanaMin * 60000) return false;
  }
  await admin.from("mc_push_log").upsert({ clave, enviado: new Date().toISOString() }, { onConflict: "clave" });
  return true;
}

interface Aviso { titulo: string; texto: string; url: string; tag?: string }

async function enviar(admin: Cliente, userId: string, aviso: Aviso, pref: string | null, fallos?: string[]): Promise<number> {
  const { data: subs } = await admin.from("mc_push_suscripciones").select("id,endpoint,p256dh,auth,prefs").eq("user_id", userId);
  let n = 0;
  for (const s of subs ?? []) {
    if (pref && s.prefs && s.prefs[pref] === false) continue;
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify(aviso), { TTL: 2 * 24 * 3600, urgency: "high" });
      n++;
    } catch (e) {
      const cod = (e as { statusCode?: number }).statusCode;
      if (fallos) fallos.push(String(cod || (e as Error).message || "error").slice(0, 40));
      // El celular ya no acepta avisos (se desinstaló o se quitó el permiso)
      if (cod === 404 || cod === 410) await admin.from("mc_push_suscripciones").delete().eq("id", s.id);
    }
  }
  return n;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return responder({ error: "Método no permitido" }, 405);
  try {
    const auth = req.headers.get("Authorization") ?? "";
    const comoUsuario = createClient(URL_SB, LLAVE_ANON, { global: { headers: { Authorization: auth } } });
    const { data: { user } } = await comoUsuario.auth.getUser();
    if (!user) return responder({ error: "Debes iniciar sesión" }, 401);
    const admin = createClient(URL_SB, LLAVE_SERVICIO);
    const cuerpo = await req.json().catch(() => ({}));
    const tipo = String(cuerpo.tipo || "");
    const k = await llaves(admin);
    if (tipo === "clave") return responder({ publicKey: k.publica });
    webpush.setVapidDetails("mailto:avisos@motocontable.app", k.publica, k.privada);

    // ¿Quién llama? (si es del equipo)
    const { data: yo } = await admin.from("mc_equipo").select("id,empresa_id,nombre,activo").eq("user_id", user.id).eq("activo", true).maybeSingle();

    if (tipo === "prueba") {
      const fallos: string[] = [];
      const n = await enviar(admin, user.id, { titulo: "Avisos activados", texto: "Así te llegarán los avisos de MotoContable.", url: "./", tag: "prueba" }, null, fallos);
      return responder({ enviados: n, fallos });
    }

    if (tipo === "entrada") {
      if (!yo) return responder({ enviados: 0, motivo: "no es del equipo" });
      if (!(await unaVez(admin, "entrada:" + yo.id, 20))) return responder({ enviados: 0, motivo: "reciente" });
      const nombre = String(yo.nombre || "Alguien").split(" ")[0];
      const n = await enviar(admin, yo.empresa_id, { titulo: `${nombre} entró a la app`, texto: "Está en línea ahora.", url: "./#ir=equipo", tag: "entrada-" + yo.id }, "entradas");
      return responder({ enviados: n });
    }

    if (tipo === "solicitud") {
      if (!yo) return responder({ error: "No perteneces a un equipo" }, 403);
      const { data: s } = await admin.from("mc_solicitudes").select("id,miembro_id,empresa_id,tipo,estado,datos,creado").eq("id", String(cuerpo.id || "")).maybeSingle();
      if (!s || s.miembro_id !== yo.id || s.estado !== "pendiente") return responder({ enviados: 0, motivo: "no válida" });
      if (Date.now() - new Date(s.creado).getTime() > 15 * 60000) return responder({ enviados: 0, motivo: "vieja" });
      if (!(await unaVez(admin, "sol:" + s.id, null))) return responder({ enviados: 0, motivo: "ya avisada" });
      const d = s.datos || {}, nombre = String(yo.nombre || "Alguien").split(" ")[0];
      const veh = [d.vehiculo, d.modelo].filter(Boolean).join(" ") || "Vehículo";
      const n = await enviar(admin, s.empresa_id, {
        titulo: s.tipo === "venta" ? `${nombre} quiere vender` : `${nombre} propone una compra`,
        texto: `${veh} · ${pesos(d.precio)}${d.cliente ? " · cliente: " + d.cliente : ""}. Toca para aprobar.`,
        url: "./#ir=solicitudes", tag: "sol-" + s.id,
      }, "solicitudes");
      return responder({ enviados: n });
    }

    if (tipo === "respuesta") {
      const { data: s } = await admin.from("mc_solicitudes").select("id,miembro_id,empresa_id,tipo,estado,datos,respuesta").eq("id", String(cuerpo.id || "")).maybeSingle();
      if (!s || s.empresa_id !== user.id || !["aprobada", "rechazada"].includes(s.estado)) return responder({ enviados: 0, motivo: "no válida" });
      if (!(await unaVez(admin, "resp:" + s.id, null))) return responder({ enviados: 0, motivo: "ya avisada" });
      const { data: m } = await admin.from("mc_equipo").select("user_id").eq("id", s.miembro_id).maybeSingle();
      if (!m || !m.user_id) return responder({ enviados: 0, motivo: "sin cuenta" });
      const d = s.datos || {}, r = s.respuesta || {};
      const veh = [d.vehiculo, d.modelo].filter(Boolean).join(" ") || "Vehículo";
      const aviso: Aviso = s.estado === "aprobada"
        ? { titulo: s.tipo === "venta" ? "Venta aprobada" : "Compra aprobada", texto: `${veh}${Number(r.comision) > 0 ? " · ganaste " + pesos(r.comision) : ""}${r.nota ? " · " + r.nota : ""}`, url: "./#ir=misventas", tag: "resp-" + s.id }
        : { titulo: "Solicitud no aprobada", texto: `${veh}${r.motivo ? " · " + r.motivo : ""}`, url: "./#ir=misventas", tag: "resp-" + s.id };
      const n = await enviar(admin, m.user_id, aviso, "respuestas");
      return responder({ enviados: n });
    }

    if (tipo === "novedad") {
      // (dueño) la app se actualizó con algo nuevo: avisa una vez a cada persona de su equipo
      const version = String(cuerpo.version || "").slice(0, 20);
      if (!/^[0-9.]{6,20}$/.test(version)) return responder({ enviados: 0, motivo: "no válida" });
      if (!(await unaVez(admin, "nov:" + user.id + ":" + version, null))) return responder({ enviados: 0, motivo: "ya avisada" });
      const { data: gente } = await admin.from("mc_equipo").select("user_id").eq("empresa_id", user.id).eq("activo", true).not("user_id", "is", null);
      const texto = String(cuerpo.texto || "").replace(/\s+/g, " ").slice(0, 140) || "Ábrela para ver lo nuevo.";
      let n = 0;
      for (const p of gente ?? []) n += await enviar(admin, p.user_id, { titulo: "Hicimos una actualización", texto: texto + " · Mírala", url: "./#ir=novedades", tag: "novedad-" + version }, "novedades");
      return responder({ enviados: n });
    }

    if (tipo === "mensaje") {
      // (dueño) mensaje para todo el equipo. El texto se lee de la nube (no del pedido),
      // así solo sale lo que el dueño de verdad guardó, y cada mensaje se avisa una sola vez.
      const id = String(cuerpo.id || "").slice(0, 40);
      if (!/^[A-Za-z0-9_-]{6,40}$/.test(id)) return responder({ enviados: 0, motivo: "no válido" });
      const { data: cfg } = await admin.from("mc_config_equipo").select("aviso,empresa").eq("empresa_id", user.id).maybeSingle();
      const av = cfg && cfg.aviso;
      if (!av || av.id !== id) return responder({ enviados: 0, motivo: "no existe" });
      if (!(await unaVez(admin, "msg:" + user.id + ":" + id, null))) return responder({ enviados: 0, motivo: "ya avisado" });
      const { data: gente } = await admin.from("mc_equipo").select("user_id").eq("empresa_id", user.id).eq("activo", true).is("eliminado", null).not("user_id", "is", null);
      const texto = String(av.texto || "").replace(/\s+/g, " ").slice(0, 160);
      const titulo = "Mensaje de " + (String(cfg.empresa || "").slice(0, 40) || "tu jefe");
      let n = 0;
      for (const p of gente ?? []) n += await enviar(admin, p.user_id, { titulo, texto, url: "./#ir=mensaje", tag: "mensaje-" + id }, "mensajes");
      return responder({ enviados: n });
    }

    if (tipo === "inventario") {
      // (dueño) vehículos que entraron o salieron. Todo se verifica contra sus propios registros.
      const lista = Array.isArray(cuerpo.cambios) ? cuerpo.cambios.slice(0, 15) : [];
      const entran: string[] = [], salen: string[] = [], vendidos: string[] = [];
      const limite = Date.now() - 24 * 3600 * 1000;
      for (const c of lista) {
        const col = String(c && c.coleccion || ""), id = String(c && c.id || "").slice(0, 200), ev = String(c && c.evento || "");
        if (!["motos", "carros"].includes(col) || !id || !["entra", "sale"].includes(ev)) continue;
        const { data: r } = await admin.from("mc_registros").select("data,deleted_at,created_at").eq("user_id", user.id).eq("coleccion", col).eq("id", id).maybeSingle();
        if (!r) continue;
        if (ev === "entra" && (r.deleted_at || new Date(r.created_at).getTime() < limite)) continue;
        if (ev === "sale" && (!r.deleted_at || new Date(r.deleted_at).getTime() < limite)) continue;
        if (!(await unaVez(admin, "inv:" + ev + ":" + user.id + ":" + col + ":" + id, null))) continue;
        const d = r.data || {};
        const nom = [d.nombre, d.modelo].filter(Boolean).join(" ").slice(0, 60) || (col === "carros" ? "Un carro" : "Una moto");
        const nomPlaca = nom + (d.placa ? " · " + String(d.placa).toUpperCase().slice(0, 10) : "");
        if (ev === "entra") entran.push(nomPlaca);
        else {
          // ¿Se vendió? (hay una venta de ese vehículo en las últimas 24 h)
          const { data: v } = await admin.from("mc_registros").select("id").eq("user_id", user.id).eq("coleccion", "ventas").is("deleted_at", null).eq("data->>vehiculoId", id).gte("created_at", new Date(limite).toISOString()).limit(1);
          if (v && v.length) vendidos.push(nomPlaca); else salen.push(nomPlaca);
        }
      }
      const avisos: Aviso[] = [];
      const lst = (L: string[]) => L.slice(0, 3).join(", ") + (L.length > 3 ? ` y ${L.length - 3} más` : "");
      const marca = Date.now().toString(36);
      if (entran.length) avisos.push({ titulo: entran.length === 1 ? "Llegó un vehículo nuevo" : `Llegaron ${entran.length} vehículos nuevos`, texto: lst(entran) + ". Ya está en el inventario: ofrécelo.", url: "./#ir=inventario", tag: "inv-entra-" + marca });
      if (vendidos.length) avisos.push({ titulo: vendidos.length === 1 ? "Se vendió un vehículo" : `Se vendieron ${vendidos.length} vehículos`, texto: lst(vendidos) + ". Ya no está disponible.", url: "./#ir=inventario", tag: "inv-vend-" + marca });
      if (salen.length) avisos.push({ titulo: salen.length === 1 ? "Salió un vehículo del inventario" : `Salieron ${salen.length} vehículos del inventario`, texto: lst(salen) + ". Ya no lo ofrezcas.", url: "./#ir=inventario", tag: "inv-sale-" + marca });
      if (!avisos.length) return responder({ enviados: 0, motivo: "nada nuevo" });
      const { data: gente } = await admin.from("mc_equipo").select("user_id").eq("empresa_id", user.id).eq("activo", true).is("eliminado", null).not("user_id", "is", null);
      let n = 0;
      for (const p of gente ?? []) for (const a of avisos) n += await enviar(admin, p.user_id, a, "inventario");
      return responder({ enviados: n, entran: entran.length, vendidos: vendidos.length, salen: salen.length });
    }

    return responder({ error: "Tipo de aviso desconocido" }, 400);
  } catch (e) {
    return responder({ error: (e as Error).message || "Error" }, 500);
  }
});
