-- ════════════════════════════════════════════════════════════════════════════
-- Traspasos · 18_pagos_secretaria.sql
-- Confirmación de los pagos en efectivo que le haces a tu secretaria
-- (o a la persona que te hace los trámites).
--
--  • Tú registras el pago desde Traspasos: queda "Esperando confirmación".
--  • Ella abre SU enlace (secretaria.html) y confirma que recibió el dinero con
--    SU clave de 6 dígitos (la crea ella; tú nunca la ves) o con Face ID / huella.
--    También puede decir "No lo recibí".
--  • Un pago confirmado queda sellado con número de recibo, fecha, hora y cómo lo
--    confirmó. NADIE lo puede cambiar ni borrar: ni tú, ni ella, ni la app.
--  • Avisa si vas a pagar dos veces el mismo trámite.
--  • La clave se guarda cifrada (bcrypt). 5 claves malas → bloqueo de 15 minutos;
--    10 seguidas → bloqueo hasta que tú le permitas crear una clave nueva.
--  • Ella NO entra a MotoContable ni a Traspasos: solo ve SUS pagos.
--  • El enlace lleva un código aleatorio largo, imposible de adivinar; aun así,
--    sin la clave o la huella no se puede confirmar nada.
--  • Todo queda en un historial que ven los dos (clave creada, clave cambiada,
--    dispositivo agregado, pagos confirmados…).
--  • NO toca ninguna tabla ni dato existente. Se puede ejecutar más de una vez.
-- Instalación: supabase/LEEME.md → FASE 23.
-- ════════════════════════════════════════════════════════════════════════════

begin;

create extension if not exists pgcrypto with schema extensions;

-- ── Tablas ───────────────────────────────────────────────────────────────────
create table if not exists public.tv_tramitadores (
  id                      uuid        primary key default gen_random_uuid(),
  user_id                 uuid        not null references auth.users(id) on delete cascade,
  nombre                  text        not null check (length(nombre) between 1 and 80),
  dueno_nombre            text        not null default '' check (length(dueno_nombre) <= 80),
  telefono                text        not null default '' check (length(telefono) <= 20),
  token                   text        not null unique check (length(token) between 32 and 100),
  cedula_hash             text        not null,
  cedula_fin              text        not null default '',
  clave_hash              text,
  clave_creada_en         timestamptz,
  puede_crear_clave       boolean     not null default true,
  intentos                integer     not null default 0,
  bloqueada_hasta         timestamptz,
  recuperacion_pedida_en  timestamptz,
  activo                  boolean     not null default true,
  creado_en               timestamptz not null default now(),
  ultimo_acceso           timestamptz
);
create index if not exists tv_tramitadores_user_idx on public.tv_tramitadores (user_id);

create table if not exists public.tv_pagos (
  id              uuid        primary key default gen_random_uuid(),
  user_id         uuid        not null references auth.users(id) on delete cascade,
  tramitador_id   uuid        not null references public.tv_tramitadores(id) on delete restrict,
  tipo            text        not null default 'pago' check (tipo in ('pago','devolucion')),
  tramite_id      text        check (tramite_id is null or length(tramite_id) <= 60),
  placa           text        not null default '' check (length(placa) <= 20),
  vehiculo        text        not null default '' check (length(vehiculo) <= 120),
  comprador       text        not null default '' check (length(comprador) <= 120),
  concepto        text        not null default '' check (length(concepto) <= 120),
  monto           bigint      not null check (monto > 0 and monto < 1000000000),
  nota            text        not null default '' check (length(nota) <= 500),
  estado          text        not null default 'pendiente'
                  check (estado in ('pendiente','confirmado','no_recibido','anulado')),
  creado_en       timestamptz not null default now(),
  respondido_en   timestamptz,
  metodo          text        check (metodo in ('clave','biometria')),
  navegador       text,
  respuesta_nota  text        check (respuesta_nota is null or length(respuesta_nota) <= 500),
  recibo          integer,
  anulado_en      timestamptz,
  anulado_motivo  text
);
create index if not exists tv_pagos_user_idx on public.tv_pagos (user_id, creado_en desc);
create index if not exists tv_pagos_tram_idx on public.tv_pagos (tramitador_id, creado_en desc);
create unique index if not exists tv_pagos_recibo_idx on public.tv_pagos (user_id, recibo) where recibo is not null;

create table if not exists public.tv_tram_eventos (
  id             bigserial   primary key,
  tramitador_id  uuid        not null references public.tv_tramitadores(id) on delete cascade,
  tipo           text        not null,
  detalle        text        not null default '',
  creado_en      timestamptz not null default now()
);
create index if not exists tv_tram_eventos_idx on public.tv_tram_eventos (tramitador_id, creado_en desc);

-- Dispositivos con Face ID / huella (solo la llave PÚBLICA; la privada nunca sale del celular)
create table if not exists public.tv_tram_llaves (
  id             uuid        primary key default gen_random_uuid(),
  tramitador_id  uuid        not null references public.tv_tramitadores(id) on delete cascade,
  credencial     text        not null unique check (length(credencial) between 16 and 1400),
  llave          jsonb       not null,
  alg            integer     not null check (alg in (-7, -257)),
  contador       bigint      not null default 0,
  dispositivo    text        not null default '' check (length(dispositivo) <= 80),
  creado_en      timestamptz not null default now(),
  ultimo_uso     timestamptz
);
create index if not exists tv_tram_llaves_idx on public.tv_tram_llaves (tramitador_id);

-- Retos de un solo uso para Face ID / huella (duran 5 minutos)
create table if not exists public.tv_tram_retos (
  reto           text        primary key,
  tramitador_id  uuid        not null references public.tv_tramitadores(id) on delete cascade,
  tipo           text        not null check (tipo in ('registro','confirmar')),
  pago_id        uuid,
  decision       text,
  expira_en      timestamptz not null,
  creado_en      timestamptz not null default now()
);

-- Nadie lee ni escribe estas tablas directamente: todo pasa por las funciones.
alter table public.tv_tramitadores enable row level security;
alter table public.tv_pagos        enable row level security;
alter table public.tv_tram_eventos enable row level security;
alter table public.tv_tram_llaves  enable row level security;
alter table public.tv_tram_retos   enable row level security;
revoke all on public.tv_tramitadores, public.tv_pagos, public.tv_tram_eventos,
              public.tv_tram_llaves, public.tv_tram_retos from public, anon, authenticated;
revoke all on sequence public.tv_tram_eventos_id_seq from public, anon, authenticated;

-- ── Candado: un pago confirmado o anulado queda sellado ─────────────────────
create or replace function public.tv__pagos_sello()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    -- Solo se borra si se elimina la cuenta completa del dueño (borrado en cascada)
    if pg_trigger_depth() > 1 then return old; end if;
    raise exception 'Los pagos no se pueden borrar. Si fue un error, anúlalo.';
  end if;
  if old.estado in ('confirmado', 'anulado') then
    raise exception 'Este pago ya está %, no se puede cambiar.', old.estado;
  end if;
  if new.id <> old.id or new.user_id <> old.user_id or new.tramitador_id <> old.tramitador_id
     or new.tipo <> old.tipo or new.monto <> old.monto or new.creado_en <> old.creado_en
     or new.tramite_id is distinct from old.tramite_id or new.placa <> old.placa
     or new.concepto <> old.concepto then
    raise exception 'Los datos de un pago registrado no se pueden cambiar. Anúlalo y regístralo de nuevo.';
  end if;
  return new;
end
$$;
drop trigger if exists tv_pagos_sello on public.tv_pagos;
create trigger tv_pagos_sello before update or delete on public.tv_pagos
  for each row execute function public.tv__pagos_sello();

-- ── Ayudantes internos (no se pueden llamar desde la app) ────────────────────
create or replace function public.tv__token()
returns text
language sql
volatile
set search_path = ''
as $$
  select translate(encode(extensions.gen_random_bytes(30), 'base64'), '+/=', '-_')
$$;

create or replace function public.tv__digitos(p text)
returns text
language sql
immutable
set search_path = ''
as $$ select regexp_replace(coalesce(p, ''), '\D', '', 'g') $$;

-- Una clave de 6 dígitos que no sea fácil de adivinar
create or replace function public.tv__clave_valida(p_clave text, p_cedula text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare i int; asc_ok boolean := true; desc_ok boolean := true;
begin
  if p_clave !~ '^[0-9]{6}$' then return 'La clave debe tener exactamente 6 números.'; end if;
  if p_clave ~ '^(.)\1{5}$' then return 'La clave no puede ser el mismo número repetido.'; end if;
  for i in 2..6 loop
    if (substr(p_clave, i, 1)::int - substr(p_clave, i - 1, 1)::int + 10) % 10 <> 1 then asc_ok := false; end if;
    if (substr(p_clave, i - 1, 1)::int - substr(p_clave, i, 1)::int + 10) % 10 <> 1 then desc_ok := false; end if;
  end loop;
  if asc_ok or desc_ok then return 'La clave no puede ser una escalera como 123456.'; end if;
  if length(p_cedula) >= 6 and position(p_clave in p_cedula) > 0 then
    return 'La clave no puede ser parte de tu cédula.';
  end if;
  if p_clave in ('121212', '112233', '123123', '696969', '101010', '202020', '131313', '159753', '147258', '252525') then
    return 'Esa clave es muy común. Escoge otra.';
  end if;
  return null;
end
$$;

create or replace function public.tv__pesos(p bigint)
returns text
language sql
immutable
set search_path = ''
as $$ select '$' || replace(to_char(p, 'FM999,999,999,999'), ',', '.') $$;

create or replace function public.tv__evento(p_tram uuid, p_tipo text, p_detalle text)
returns void
language sql
set search_path = ''
as $$ insert into public.tv_tram_eventos (tramitador_id, tipo, detalle) values (p_tram, p_tipo, left(coalesce(p_detalle, ''), 300)) $$;

-- Estado del bloqueo de una persona
create or replace function public.tv__bloqueo(t public.tv_tramitadores)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select case
    when t.bloqueada_hasta = 'infinity'::timestamptz then jsonb_build_object('ok', false, 'error', 'bloqueo_total')
    when t.bloqueada_hasta > now() then jsonb_build_object('ok', false, 'error', 'bloqueada', 'hasta', t.bloqueada_hasta)
    else jsonb_build_object('ok', true) end
$$;

-- Registra un fallo (clave o cédula mala) y aplica el bloqueo que corresponda
create or replace function public.tv__fallo(p_tram uuid, p_que text)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare n int;
begin
  update public.tv_tramitadores set intentos = intentos + 1 where id = p_tram returning intentos into n;
  if n >= 10 then
    update public.tv_tramitadores set bloqueada_hasta = 'infinity' where id = p_tram;
    perform public.tv__evento(p_tram, 'bloqueo_total', 'Bloqueo por 10 intentos fallidos seguidos');
    return jsonb_build_object('ok', false, 'error', 'bloqueo_total');
  elsif n % 5 = 0 then
    update public.tv_tramitadores set bloqueada_hasta = now() + interval '15 minutes' where id = p_tram;
    perform public.tv__evento(p_tram, 'bloqueo', 'Bloqueo de 15 minutos por 5 intentos fallidos');
    return jsonb_build_object('ok', false, 'error', 'bloqueada', 'hasta', now() + interval '15 minutes');
  end if;
  return jsonb_build_object('ok', false, 'error', p_que, 'quedan', 5 - (n % 5));
end
$$;

-- Comprueba la clave; si es correcta reinicia los intentos
create or replace function public.tv__comprobar_clave(p_tram uuid, p_clave text)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare t public.tv_tramitadores%rowtype; b jsonb;
begin
  select * into t from public.tv_tramitadores where id = p_tram for update;
  if not found or not t.activo then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  if t.clave_hash is null then return jsonb_build_object('ok', false, 'error', 'sin_clave'); end if;
  b := public.tv__bloqueo(t);
  if not (b->>'ok')::boolean then return b; end if;
  if coalesce(p_clave, '') !~ '^[0-9]{6}$' or extensions.crypt(p_clave, t.clave_hash) <> t.clave_hash then
    return public.tv__fallo(p_tram, 'clave');
  end if;
  update public.tv_tramitadores set intentos = 0, bloqueada_hasta = null where id = p_tram and intentos > 0;
  return jsonb_build_object('ok', true);
end
$$;

-- Ella responde un pago (confirmado / no_recibido). Aquí se sella el recibo.
create or replace function public.tv__responder(
  p_tram uuid, p_pago uuid, p_decision text, p_nota text, p_metodo text, p_navegador text)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare p public.tv_pagos%rowtype; n int; ahora timestamptz := now();
begin
  if p_decision not in ('confirmado', 'no_recibido') then return jsonb_build_object('ok', false, 'error', 'decision'); end if;
  select * into p from public.tv_pagos where id = p_pago and tramitador_id = p_tram for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_existe'); end if;
  if p.estado = 'confirmado' then
    return jsonb_build_object('ok', false, 'error', 'ya_confirmado', 'recibo', p.recibo, 'respondido_en', p.respondido_en);
  end if;
  if p.estado = 'anulado' then return jsonb_build_object('ok', false, 'error', 'anulado'); end if;
  if p_decision = 'no_recibido' and p.estado = 'no_recibido' then
    return jsonb_build_object('ok', false, 'error', 'ya_respondido');
  end if;
  if p_decision = 'confirmado' then
    perform pg_advisory_xact_lock(hashtext('tv_recibo:' || p.user_id::text));
    select coalesce(max(recibo), 0) + 1 into n from public.tv_pagos where user_id = p.user_id;
  end if;
  update public.tv_pagos
     set estado = p_decision, respondido_en = ahora, metodo = p_metodo,
         navegador = left(coalesce(p_navegador, ''), 300),
         respuesta_nota = nullif(left(trim(coalesce(p_nota, '')), 500), ''),
         recibo = n
   where id = p_pago;
  perform public.tv__evento(p_tram, p_decision,
    case when p_decision = 'confirmado'
      then 'Confirmó ' || case when p.tipo = 'devolucion' then 'la devolución' else 'el pago' end
           || ' de ' || public.tv__pesos(p.monto) || coalesce(' · ' || nullif(p.placa, ''), '')
           || ' con ' || case when p_metodo = 'biometria' then 'Face ID / huella' else 'su clave' end || ' · Recibo N.º ' || lpad(n::text, 4, '0')
      else 'Dijo que NO recibió ' || public.tv__pesos(p.monto) || coalesce(' · ' || nullif(p.placa, ''), '') end);
  return jsonb_build_object('ok', true, 'estado', p_decision, 'recibo', n, 'respondido_en', ahora);
end
$$;

-- ══ Funciones de ELLA (enlace, sin cuenta) ═══════════════════════════════════

-- Ver sus pagos y su estado. Con solo el enlace se puede MIRAR; para confirmar
-- se necesita la clave o la huella.
create or replace function public.tv_sec_ver(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t public.tv_tramitadores%rowtype;
begin
  select * into t from public.tv_tramitadores where token = p_token;
  if not found then return null; end if;
  if not t.activo then return jsonb_build_object('inactivo', true, 'nombre', t.nombre, 'dueno', t.dueno_nombre); end if;
  update public.tv_tramitadores set ultimo_acceso = now() where id = t.id;
  return jsonb_build_object(
    'nombre', t.nombre,
    'dueno', t.dueno_nombre,
    'tiene_clave', t.clave_hash is not null,
    'puede_crear_clave', t.clave_hash is null and t.puede_crear_clave,
    'clave_creada_en', t.clave_creada_en,
    'bloqueo', public.tv__bloqueo(t),
    'recuperacion_pedida_en', t.recuperacion_pedida_en,
    'llaves', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'dispositivo', l.dispositivo,
                          'creado_en', l.creado_en, 'ultimo_uso', l.ultimo_uso) order by l.creado_en)
                        from public.tv_tram_llaves l where l.tramitador_id = t.id), '[]'::jsonb),
    'pagos', coalesce((select jsonb_agg(x order by x.creado_en desc) from (
                        select p.id, p.tipo, p.placa, p.vehiculo, p.comprador, p.concepto, p.monto, p.nota,
                               p.estado, p.creado_en, p.respondido_en, p.metodo, p.recibo, p.respuesta_nota,
                               p.anulado_en, p.anulado_motivo
                          from public.tv_pagos p where p.tramitador_id = t.id
                         order by p.creado_en desc limit 300) x), '[]'::jsonb),
    'eventos', coalesce((select jsonb_agg(e order by e.creado_en desc) from (
                        select ev.tipo, ev.detalle, ev.creado_en from public.tv_tram_eventos ev
                         where ev.tramitador_id = t.id order by ev.creado_en desc limit 40) e), '[]'::jsonb));
end
$$;

-- Crear su clave (la primera vez, o cuando el dueño le permite una nueva).
-- Pide la cédula para comprobar que es ella.
create or replace function public.tv_sec_crear_clave(p_token text, p_cedula text, p_clave text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t public.tv_tramitadores%rowtype; b jsonb; cc text := public.tv__digitos(p_cedula); msg text; primera boolean;
begin
  select * into t from public.tv_tramitadores where token = p_token for update;
  if not found or not t.activo then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  if t.clave_hash is not null or not t.puede_crear_clave then return jsonb_build_object('ok', false, 'error', 'ya_tiene_clave'); end if;
  b := public.tv__bloqueo(t);
  if not (b->>'ok')::boolean then return b; end if;
  if cc = '' or extensions.crypt(cc, t.cedula_hash) <> t.cedula_hash then return public.tv__fallo(t.id, 'cedula'); end if;
  msg := public.tv__clave_valida(p_clave, cc);
  if msg is not null then return jsonb_build_object('ok', false, 'error', 'clave_debil', 'mensaje', msg); end if;
  primera := t.clave_creada_en is null;
  update public.tv_tramitadores
     set clave_hash = extensions.crypt(p_clave, extensions.gen_salt('bf', 10)), clave_creada_en = now(),
         puede_crear_clave = false, intentos = 0, bloqueada_hasta = null, recuperacion_pedida_en = null
   where id = t.id;
  perform public.tv__evento(t.id, 'clave_creada', case when primera then 'Creó su clave' else 'Creó una clave nueva' end);
  return jsonb_build_object('ok', true);
end
$$;

-- Comprobar la clave (para desbloquear la pantalla o antes de agregar Face ID / huella)
create or replace function public.tv_sec_comprobar(p_token text, p_clave text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t_id uuid;
begin
  select id into t_id from public.tv_tramitadores where token = p_token;
  if t_id is null then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  return public.tv__comprobar_clave(t_id, p_clave);
end
$$;

-- Confirmar (o decir que no recibió) un pago con la clave
create or replace function public.tv_sec_responder(
  p_token text, p_clave text, p_pago uuid, p_decision text, p_nota text default null, p_navegador text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t_id uuid; r jsonb;
begin
  select id into t_id from public.tv_tramitadores where token = p_token;
  if t_id is null then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  r := public.tv__comprobar_clave(t_id, p_clave);
  if not (r->>'ok')::boolean then return r; end if;
  return public.tv__responder(t_id, p_pago, p_decision, p_nota, 'clave', p_navegador);
end
$$;

-- Olvidó la clave: con su cédula le pide al dueño que le permita crear una nueva
create or replace function public.tv_sec_olvide(p_token text, p_cedula text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t public.tv_tramitadores%rowtype; cc text := public.tv__digitos(p_cedula);
begin
  select * into t from public.tv_tramitadores where token = p_token for update;
  if not found or not t.activo then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  if t.bloqueada_hasta > now() and t.bloqueada_hasta <> 'infinity'::timestamptz then
    return jsonb_build_object('ok', false, 'error', 'bloqueada', 'hasta', t.bloqueada_hasta);
  end if;
  if cc = '' or extensions.crypt(cc, t.cedula_hash) <> t.cedula_hash then
    if t.bloqueada_hasta = 'infinity'::timestamptz then return jsonb_build_object('ok', false, 'error', 'cedula', 'quedan', 0); end if;
    return public.tv__fallo(t.id, 'cedula');
  end if;
  update public.tv_tramitadores set recuperacion_pedida_en = now() where id = t.id;
  perform public.tv__evento(t.id, 'recuperacion', 'Pidió crear una clave nueva');
  return jsonb_build_object('ok', true);
end
$$;

-- Quitar un dispositivo con Face ID / huella (por ejemplo, si cambió de celular)
create or replace function public.tv_sec_quitar_llave(p_token text, p_clave text, p_llave uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t_id uuid; r jsonb; d text;
begin
  select id into t_id from public.tv_tramitadores where token = p_token;
  if t_id is null then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  r := public.tv__comprobar_clave(t_id, p_clave);
  if not (r->>'ok')::boolean then return r; end if;
  delete from public.tv_tram_llaves where id = p_llave and tramitador_id = t_id returning dispositivo into d;
  if d is null then return jsonb_build_object('ok', false, 'error', 'no_existe'); end if;
  perform public.tv__evento(t_id, 'llave_quitada', 'Quitó Face ID / huella de ' || coalesce(nullif(d, ''), 'un dispositivo'));
  return jsonb_build_object('ok', true);
end
$$;

-- ══ Funciones del SERVIDOR (solo la función tv-secretaria, con la llave de servicio) ══

-- Paso 1 para agregar Face ID / huella: comprueba la clave y entrega un reto
create or replace function public.tv_srv_reto_registro(p_token text, p_clave text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t public.tv_tramitadores%rowtype; r jsonb; reto text := public.tv__token();
begin
  select * into t from public.tv_tramitadores where token = p_token;
  if not found then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  r := public.tv__comprobar_clave(t.id, p_clave);
  if not (r->>'ok')::boolean then return r; end if;
  if (select count(*) from public.tv_tram_llaves where tramitador_id = t.id) >= 5 then
    return jsonb_build_object('ok', false, 'error', 'muchas_llaves');
  end if;
  delete from public.tv_tram_retos where expira_en < now();
  insert into public.tv_tram_retos (reto, tramitador_id, tipo, expira_en) values (reto, t.id, 'registro', now() + interval '5 minutes');
  return jsonb_build_object('ok', true, 'reto', reto, 'tramitador_id', t.id, 'nombre', t.nombre,
    'excluir', coalesce((select jsonb_agg(credencial) from public.tv_tram_llaves where tramitador_id = t.id), '[]'::jsonb));
end
$$;

-- Paso 1 para confirmar con Face ID / huella: entrega un reto atado a ESE pago y ESA decisión
create or replace function public.tv_srv_reto_confirmar(p_token text, p_pago uuid, p_decision text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t public.tv_tramitadores%rowtype; b jsonb; p public.tv_pagos%rowtype; reto text := public.tv__token();
begin
  select * into t from public.tv_tramitadores where token = p_token;
  if not found or not t.activo then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  b := public.tv__bloqueo(t);
  if not (b->>'ok')::boolean then return b; end if;
  if p_decision not in ('confirmado', 'no_recibido') then return jsonb_build_object('ok', false, 'error', 'decision'); end if;
  select * into p from public.tv_pagos where id = p_pago and tramitador_id = t.id;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_existe'); end if;
  if p.estado = 'confirmado' then return jsonb_build_object('ok', false, 'error', 'ya_confirmado', 'recibo', p.recibo, 'respondido_en', p.respondido_en); end if;
  if p.estado = 'anulado' then return jsonb_build_object('ok', false, 'error', 'anulado'); end if;
  if not exists (select 1 from public.tv_tram_llaves where tramitador_id = t.id) then
    return jsonb_build_object('ok', false, 'error', 'sin_llaves');
  end if;
  delete from public.tv_tram_retos where expira_en < now();
  insert into public.tv_tram_retos (reto, tramitador_id, tipo, pago_id, decision, expira_en)
  values (reto, t.id, 'confirmar', p.id, p_decision, now() + interval '5 minutes');
  return jsonb_build_object('ok', true, 'reto', reto,
    'credenciales', (select jsonb_agg(credencial) from public.tv_tram_llaves where tramitador_id = t.id));
end
$$;

-- Usa (y borra) un reto: solo sirve una vez y solo para quien lo pidió
create or replace function public.tv_srv_tomar_reto(p_token text, p_reto text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare r public.tv_tram_retos%rowtype;
begin
  delete from public.tv_tram_retos x
   using public.tv_tramitadores t
   where x.reto = p_reto and t.id = x.tramitador_id and t.token = p_token and t.activo
  returning x.* into r;
  if r.reto is null or r.expira_en < now() then return jsonb_build_object('ok', false, 'error', 'reto'); end if;
  return jsonb_build_object('ok', true, 'tramitador_id', r.tramitador_id, 'tipo', r.tipo,
                            'pago_id', r.pago_id, 'decision', r.decision);
end
$$;

create or replace function public.tv_srv_guardar_llave(
  p_tram uuid, p_credencial text, p_llave jsonb, p_alg integer, p_contador bigint, p_dispositivo text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare d text := left(coalesce(nullif(trim(p_dispositivo), ''), 'Celular'), 80); v_id uuid;
begin
  insert into public.tv_tram_llaves (tramitador_id, credencial, llave, alg, contador, dispositivo)
  values (p_tram, p_credencial, p_llave, p_alg, coalesce(p_contador, 0), d)
  on conflict (credencial) do nothing
  returning id into v_id;
  if v_id is null then return jsonb_build_object('ok', false, 'error', 'repetida'); end if;
  perform public.tv__evento(p_tram, 'llave_agregada', 'Activó Face ID / huella en ' || d);
  return jsonb_build_object('ok', true, 'llave', v_id);
end
$$;

create or replace function public.tv_srv_llave(p_tram uuid, p_credencial text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('llave', l.llave, 'alg', l.alg, 'contador', l.contador)
    from public.tv_tram_llaves l where l.tramitador_id = p_tram and l.credencial = p_credencial
$$;

-- Paso final con Face ID / huella (la firma ya fue verificada por la función)
create or replace function public.tv_srv_confirmar(
  p_tram uuid, p_pago uuid, p_decision text, p_nota text, p_credencial text, p_contador bigint, p_navegador text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare c bigint;
begin
  select contador into c from public.tv_tram_llaves where tramitador_id = p_tram and credencial = p_credencial for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'llave'); end if;
  -- Contador de firmas: si retrocede, alguien copió la llave
  if p_contador > 0 and p_contador <= c then return jsonb_build_object('ok', false, 'error', 'contador'); end if;
  update public.tv_tram_llaves set contador = greatest(c, p_contador), ultimo_uso = now()
   where tramitador_id = p_tram and credencial = p_credencial;
  return public.tv__responder(p_tram, p_pago, p_decision, p_nota, 'biometria', p_navegador);
end
$$;

-- ══ Funciones del DUEÑO (Traspasos, con sesión iniciada) ═════════════════════

create or replace function public.tv_tram_crear(p_nombre text, p_cedula text, p_dueno_nombre text, p_telefono text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid(); cc text := public.tv__digitos(p_cedula); r public.tv_tramitadores%rowtype;
begin
  if v_uid is null then raise exception 'Inicia sesión para continuar'; end if;
  if coalesce(trim(p_nombre), '') = '' then raise exception 'Escribe el nombre'; end if;
  if length(cc) < 5 or length(cc) > 15 then raise exception 'Escribe una cédula válida'; end if;
  if (select count(*) from public.tv_tramitadores where user_id = v_uid) >= 10 then raise exception 'Máximo 10 personas'; end if;
  insert into public.tv_tramitadores (user_id, nombre, dueno_nombre, telefono, token, cedula_hash, cedula_fin)
  values (v_uid, left(trim(p_nombre), 80), left(trim(coalesce(p_dueno_nombre, '')), 80), left(public.tv__digitos(p_telefono), 20),
          public.tv__token(), extensions.crypt(cc, extensions.gen_salt('bf', 8)), right(cc, 3))
  returning * into r;
  perform public.tv__evento(r.id, 'creado', 'Acceso creado');
  return jsonb_build_object('ok', true, 'id', r.id, 'token', r.token);
end
$$;

create or replace function public.tv_tram_lista()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', t.id, 'nombre', t.nombre, 'dueno', t.dueno_nombre, 'telefono', t.telefono, 'token', t.token, 'cedula_fin', t.cedula_fin,
    'tiene_clave', t.clave_hash is not null, 'puede_crear_clave', t.clave_hash is null and t.puede_crear_clave,
    'bloqueo', public.tv__bloqueo(t), 'recuperacion_pedida_en', t.recuperacion_pedida_en,
    'activo', t.activo, 'creado_en', t.creado_en, 'ultimo_acceso', t.ultimo_acceso,
    'llaves', (select count(*) from public.tv_tram_llaves l where l.tramitador_id = t.id),
    'eventos', coalesce((select jsonb_agg(e order by e.creado_en desc) from (
                  select ev.tipo, ev.detalle, ev.creado_en from public.tv_tram_eventos ev
                   where ev.tramitador_id = t.id order by ev.creado_en desc limit 30) e), '[]'::jsonb)
  ) order by t.creado_en), '[]'::jsonb)
  from public.tv_tramitadores t where t.user_id = auth.uid()
$$;

-- Cambiar el nombre o el celular
create or replace function public.tv_tram_editar(p_id uuid, p_nombre text, p_telefono text, p_dueno_nombre text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(trim(p_nombre), '') = '' then raise exception 'Escribe el nombre'; end if;
  update public.tv_tramitadores
     set nombre = left(trim(p_nombre), 80), telefono = left(public.tv__digitos(p_telefono), 20),
         dueno_nombre = left(trim(coalesce(p_dueno_nombre, dueno_nombre)), 80)
   where id = p_id and user_id = auth.uid();
  if not found then raise exception 'No encontrado'; end if;
  return jsonb_build_object('ok', true);
end
$$;

-- Permitirle crear una clave nueva (olvidó la suya o quedó bloqueada).
-- Queda en el historial que ella ve.
create or replace function public.tv_tram_permitir_clave(p_id uuid, p_quitar_llaves boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare n int := 0;
begin
  update public.tv_tramitadores
     set clave_hash = null, puede_crear_clave = true, intentos = 0, bloqueada_hasta = null, recuperacion_pedida_en = null
   where id = p_id and user_id = auth.uid();
  if not found then raise exception 'No encontrado'; end if;
  if p_quitar_llaves then
    delete from public.tv_tram_llaves where tramitador_id = p_id;
    get diagnostics n = row_count;
  end if;
  perform public.tv__evento(p_id, 'clave_restablecida',
          coalesce((select nullif(dueno_nombre, '') from public.tv_tramitadores where id = p_id), 'El dueño') || ' le permitió crear una clave nueva'
          || case when n > 0 then ' y quitó Face ID / huella de ' || n || ' dispositivo(s)' else '' end);
  return jsonb_build_object('ok', true);
end
$$;

-- Cambiar el enlace (si se perdió el celular o se compartió por error)
create or replace function public.tv_tram_nuevo_enlace(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare tk text := public.tv__token();
begin
  update public.tv_tramitadores set token = tk where id = p_id and user_id = auth.uid();
  if not found then raise exception 'No encontrado'; end if;
  delete from public.tv_tram_retos where tramitador_id = p_id;
  perform public.tv__evento(p_id, 'enlace',
          coalesce((select nullif(dueno_nombre, '') from public.tv_tramitadores where id = p_id), 'El dueño') || ' cambió el enlace (el anterior ya no funciona)');
  return jsonb_build_object('ok', true, 'token', tk);
end
$$;

create or replace function public.tv_tram_activo(p_id uuid, p_activo boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.tv_tramitadores set activo = coalesce(p_activo, false) where id = p_id and user_id = auth.uid();
  if not found then raise exception 'No encontrado'; end if;
  perform public.tv__evento(p_id, case when p_activo then 'activado' else 'desactivado' end,
          case when p_activo then 'Acceso activado' else 'Acceso desactivado' end);
  return jsonb_build_object('ok', true);
end
$$;

-- Registrar un pago en efectivo (o una devolución). Avisa si el trámite ya tiene uno.
create or replace function public.tv_pago_registrar(
  p_tram uuid, p_tipo text, p_tramite_id text, p_placa text, p_vehiculo text, p_comprador text,
  p_concepto text, p_monto bigint, p_nota text, p_forzar boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid(); t public.tv_tramitadores%rowtype; dup jsonb; p public.tv_pagos%rowtype;
        pl text := upper(regexp_replace(coalesce(p_placa, ''), '[^A-Za-z0-9]', '', 'g'));
begin
  if v_uid is null then raise exception 'Inicia sesión para continuar'; end if;
  select * into t from public.tv_tramitadores where id = p_tram and user_id = v_uid;
  if not found then raise exception 'Persona no encontrada'; end if;
  if not t.activo then raise exception 'El acceso de % está desactivado', t.nombre; end if;
  if coalesce(p_monto, 0) <= 0 then raise exception 'Escribe el valor'; end if;
  if coalesce(p_tipo, 'pago') not in ('pago', 'devolucion') then raise exception 'Tipo inválido'; end if;
  -- ¿Ya hay un pago para este trámite o esta placa?
  if not coalesce(p_forzar, false) and coalesce(p_tipo, 'pago') = 'pago' then
    select jsonb_agg(jsonb_build_object('id', x.id, 'monto', x.monto, 'estado', x.estado, 'creado_en', x.creado_en,
                                        'recibo', x.recibo, 'concepto', x.concepto, 'nombre', t2.nombre) order by x.creado_en)
      into dup
      from public.tv_pagos x join public.tv_tramitadores t2 on t2.id = x.tramitador_id
     where x.user_id = v_uid and x.tipo = 'pago' and x.estado in ('pendiente', 'confirmado', 'no_recibido')
       and ((p_tramite_id is not null and x.tramite_id = p_tramite_id) or (pl <> '' and x.placa = pl));
    if dup is not null then return jsonb_build_object('ok', false, 'error', 'duplicado', 'pagos', dup); end if;
  end if;
  insert into public.tv_pagos (user_id, tramitador_id, tipo, tramite_id, placa, vehiculo, comprador, concepto, monto, nota)
  values (v_uid, t.id, coalesce(p_tipo, 'pago'), nullif(left(p_tramite_id, 60), ''), left(pl, 20),
          left(coalesce(trim(p_vehiculo), ''), 120), left(coalesce(trim(p_comprador), ''), 120),
          left(coalesce(trim(p_concepto), ''), 120), p_monto, left(coalesce(trim(p_nota), ''), 500))
  returning * into p;
  perform public.tv__evento(t.id, 'registrado',
    case when p.tipo = 'devolucion' then 'Devolución registrada: ' else 'Pago registrado: ' end
    || public.tv__pesos(p.monto) || coalesce(' · ' || nullif(p.placa, ''), ''));
  return jsonb_build_object('ok', true, 'id', p.id, 'creado_en', p.creado_en);
end
$$;

-- Anular un pago que aún no está confirmado (por ejemplo, si se registró por error)
create or replace function public.tv_pago_anular(p_id uuid, p_motivo text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare p public.tv_pagos%rowtype;
begin
  select * into p from public.tv_pagos where id = p_id and user_id = auth.uid() for update;
  if not found then raise exception 'Pago no encontrado'; end if;
  if p.estado = 'confirmado' then return jsonb_build_object('ok', false, 'error', 'confirmado'); end if;
  if p.estado = 'anulado' then return jsonb_build_object('ok', true); end if;
  update public.tv_pagos set estado = 'anulado', anulado_en = now(),
         anulado_motivo = nullif(left(trim(coalesce(p_motivo, '')), 200), '')
   where id = p_id;
  perform public.tv__evento(p.tramitador_id, 'anulado', 'Pago anulado: ' || public.tv__pesos(p.monto)
          || coalesce(' · ' || nullif(p.placa, ''), '') || coalesce(' · ' || nullif(trim(p_motivo), ''), ''));
  return jsonb_build_object('ok', true);
end
$$;

create or replace function public.tv_pagos_lista()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', p.id, 'tramitador_id', p.tramitador_id, 'tipo', p.tipo, 'tramite_id', p.tramite_id, 'placa', p.placa,
    'vehiculo', p.vehiculo, 'comprador', p.comprador, 'concepto', p.concepto, 'monto', p.monto, 'nota', p.nota,
    'estado', p.estado, 'creado_en', p.creado_en, 'respondido_en', p.respondido_en, 'metodo', p.metodo,
    'recibo', p.recibo, 'respuesta_nota', p.respuesta_nota, 'anulado_en', p.anulado_en, 'anulado_motivo', p.anulado_motivo
  ) order by p.creado_en desc), '[]'::jsonb)
  from (select * from public.tv_pagos where user_id = auth.uid() order by creado_en desc limit 3000) p
$$;

-- ── Permisos: cada quien solo llama lo suyo ──────────────────────────────────
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as firma, p.proname from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname like 'tv\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f.firma);
    if f.proname like 'tv\_sec\_%' then
      execute format('grant execute on function %s to anon, authenticated', f.firma);
    elsif f.proname like 'tv\_srv\_%' then
      execute format('grant execute on function %s to service_role', f.firma);
    elsif f.proname like 'tv\_tram\_%' or f.proname like 'tv\_pago%' then
      execute format('grant execute on function %s to authenticated', f.firma);
    end if;
  end loop;
end
$$;

commit;

-- Verificación: 5 tablas con RLS activado (t) y las funciones con sus permisos.
select relname as tabla, relrowsecurity as rls from pg_class
 where relname in ('tv_tramitadores','tv_pagos','tv_tram_eventos','tv_tram_llaves','tv_tram_retos') order by 1;
select proname as funcion,
       case when proname like 'tv\_\_%' then 'interna'
            when proname like 'tv\_sec\_%' then 'enlace de ella'
            when proname like 'tv\_srv\_%' then 'servidor'
            else 'dueño' end as quien
  from pg_proc where pronamespace = 'public'::regnamespace and proname like 'tv\_%' order by 2, 1;
