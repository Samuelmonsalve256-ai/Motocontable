-- ════════════════════════════════════════════════════════════════════════════
-- Traspasos · 19_avisos_secretaria.sql
-- Notificaciones de los pagos en efectivo (necesita 18_pagos_secretaria.sql).
--
--  • A ella: cuando le registras un pago, cuando se lo recuerdas y un
--    recordatorio diario (6:00 p. m.) si tiene pagos de más de un día sin confirmar.
--  • A ti, por el mismo sistema de Traspasos (aparte de MotoContable): cuando
--    ella confirma, cuando dice que no lo recibió, cuando pide una clave nueva y
--    si un pago lleva 2 días sin confirmar.
--  • La notificación solo muestra valor y placa. Confirmar sigue pidiendo su
--    clave o Face ID / huella.
--  • Solo la función tv-secretaria (llave de servicio) envía y lee las
--    suscripciones. Si cambias el enlace de ella, su celular viejo deja de recibir.
--  • NO toca datos existentes. Se puede ejecutar más de una vez.
-- Instalación: supabase/LEEME.md → FASE 24.
-- ════════════════════════════════════════════════════════════════════════════

begin;

create extension if not exists pgcrypto with schema extensions;

-- Celulares de ella que reciben notificaciones
create table if not exists public.tv_tram_push (
  id             uuid        primary key default gen_random_uuid(),
  tramitador_id  uuid        not null references public.tv_tramitadores(id) on delete cascade,
  endpoint       text        not null unique check (length(endpoint) between 10 and 1000),
  p256dh         text        not null check (length(p256dh) between 10 and 300),
  auth           text        not null check (length(auth) between 4 and 100),
  dispositivo    text        not null default '' check (length(dispositivo) <= 80),
  creado_en      timestamptz not null default now()
);
create index if not exists tv_tram_push_idx on public.tv_tram_push (tramitador_id);

-- Tus celulares (los del dueño) que reciben notificaciones de Traspasos
create table if not exists public.tv_dueno_push (
  id           uuid        primary key default gen_random_uuid(),
  user_id      uuid        not null,
  endpoint     text        not null unique check (length(endpoint) between 10 and 1000),
  p256dh       text        not null check (length(p256dh) between 10 and 300),
  auth         text        not null check (length(auth) between 4 and 100),
  dispositivo  text        not null default '' check (length(dispositivo) <= 80),
  creado_en    timestamptz not null default now()
);
create index if not exists tv_dueno_push_idx on public.tv_dueno_push (user_id);

-- Para no repetir avisos (cada aviso se envía una sola vez o cada X minutos)
create table if not exists public.tv_push_log (clave text primary key, enviado timestamptz not null default now());
-- Clave secreta del recordatorio diario (solo la usa el programador de Supabase)
create table if not exists public.tv_push_config (clave text primary key, valor text not null);
insert into public.tv_push_config (clave, valor)
values ('cron', translate(encode(extensions.gen_random_bytes(30), 'base64'), '+/=', '-_'))
on conflict (clave) do nothing;

alter table public.tv_tram_push   enable row level security;
alter table public.tv_push_log    enable row level security;
alter table public.tv_push_config enable row level security;
alter table public.tv_dueno_push  enable row level security;
revoke all on public.tv_tram_push, public.tv_dueno_push, public.tv_push_log, public.tv_push_config from public, anon, authenticated;

-- ══ Ella (enlace) ════════════════════════════════════════════════════════════
create or replace function public.tv_sec_push_guardar(p_token text, p_endpoint text, p_p256dh text, p_auth text, p_dispositivo text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare t_id uuid; nuevo boolean;
begin
  select id into t_id from public.tv_tramitadores where token = p_token and activo;
  if t_id is null then return jsonb_build_object('ok', false, 'error', 'inactivo'); end if;
  if (select count(*) from public.tv_tram_push where tramitador_id = t_id and endpoint <> p_endpoint) >= 5 then
    delete from public.tv_tram_push where id = (select id from public.tv_tram_push where tramitador_id = t_id order by creado_en limit 1);
  end if;
  nuevo := not exists (select 1 from public.tv_tram_push where endpoint = p_endpoint and tramitador_id = t_id);
  insert into public.tv_tram_push (tramitador_id, endpoint, p256dh, auth, dispositivo)
  values (t_id, p_endpoint, p_p256dh, p_auth, left(coalesce(p_dispositivo, ''), 80))
  on conflict (endpoint) do update set tramitador_id = excluded.tramitador_id, p256dh = excluded.p256dh,
    auth = excluded.auth, dispositivo = excluded.dispositivo;
  if nuevo then perform public.tv__evento(t_id, 'avisos', 'Activó las notificaciones en ' || coalesce(nullif(p_dispositivo, ''), 'un dispositivo')); end if;
  return jsonb_build_object('ok', true);
end
$$;

create or replace function public.tv_sec_push_quitar(p_token text, p_endpoint text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.tv_tram_push p using public.tv_tramitadores t
   where p.endpoint = p_endpoint and t.id = p.tramitador_id and t.token = p_token;
  return jsonb_build_object('ok', true);
end
$$;

-- ══ Servidor (solo la función tv-secretaria) ═════════════════════════════════
create or replace function public.tv_srv_una_vez(p_clave text, p_minutos integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare e timestamptz;
begin
  select enviado into e from public.tv_push_log where clave = p_clave for update;
  if found and (p_minutos is null or e > now() - make_interval(mins => p_minutos)) then return false; end if;
  insert into public.tv_push_log (clave, enviado) values (p_clave, now())
  on conflict (clave) do update set enviado = now();
  delete from public.tv_push_log where enviado < now() - interval '60 days';
  return true;
end
$$;

create or replace function public.tv_srv_vapid()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'publica', (select valor from public.tv_push_config where clave = 'vapid_publica'),
    'privada', (select valor from public.tv_push_config where clave = 'vapid_privada'))
$$;

create or replace function public.tv_srv_vapid_guardar(p_publica text, p_privada text)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.tv_push_config (clave, valor) values ('vapid_publica', p_publica), ('vapid_privada', p_privada)
  on conflict (clave) do nothing
$$;

-- Ella, por su enlace (activo)
create or replace function public.tv_srv_tram(p_token text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', t.id, 'user_id', t.user_id, 'nombre', t.nombre, 'dueno', t.dueno_nombre,
                            'token', t.token, 'recuperacion_pedida_en', t.recuperacion_pedida_en)
    from public.tv_tramitadores t where t.token = p_token and t.activo
$$;

-- Un pago con los datos de ella (para avisos)
create or replace function public.tv_srv_pago(p_pago uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', p.id, 'user_id', p.user_id, 'tramitador_id', p.tramitador_id, 'tipo', p.tipo,
           'placa', p.placa, 'concepto', p.concepto, 'monto', p.monto, 'estado', p.estado,
           'respondido_en', p.respondido_en, 'metodo', p.metodo, 'recibo', p.recibo, 'respuesta_nota', p.respuesta_nota,
           'nombre', t.nombre, 'dueno', t.dueno_nombre, 'token', t.token, 'activo', t.activo)
    from public.tv_pagos p join public.tv_tramitadores t on t.id = p.tramitador_id
   where p.id = p_pago
$$;

create or replace function public.tv_srv_subs_tram(p_tram uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth)), '[]'::jsonb)
    from public.tv_tram_push where tramitador_id = p_tram
$$;

-- Tus celulares (activados desde Traspasos)
create or replace function public.tv_srv_subs_dueno(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth)), '[]'::jsonb)
    from public.tv_dueno_push where user_id = p_user
$$;

-- Celular que ya no acepta avisos (desinstalado o permiso quitado)
create or replace function public.tv_srv_sub_borrar(p_endpoint text)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from public.tv_tram_push where endpoint = p_endpoint;
  delete from public.tv_dueno_push where endpoint = p_endpoint;
$$;

-- Recordatorio diario: qué recordar y a quién
create or replace function public.tv_srv_diario(p_secreto text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_secreto is null or p_secreto <> (select valor from public.tv_push_config where clave = 'cron') then
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object('ok', true,
    'hoy', to_char(now() at time zone 'America/Bogota', 'YYYY-MM-DD'),
    -- A ella: pagos registrados hace más de 20 horas
    'ellas', coalesce((select jsonb_agg(x) from (
        select t.id, t.token, t.nombre, t.dueno_nombre as dueno, count(*) as n, sum(p.monto) as total
          from public.tv_pagos p join public.tv_tramitadores t on t.id = p.tramitador_id
         where p.estado = 'pendiente' and t.activo and p.creado_en < now() - interval '20 hours'
         group by t.id) x), '[]'::jsonb),
    -- A ti: pagos que llevan más de 2 días sin confirmar
    'duenos', coalesce((select jsonb_agg(x) from (
        select p.user_id, min(t.nombre) as nombre, count(*) as n, sum(p.monto) as total
          from public.tv_pagos p join public.tv_tramitadores t on t.id = p.tramitador_id
         where p.estado = 'pendiente' and t.activo and p.creado_en < now() - interval '44 hours'
         group by p.user_id) x), '[]'::jsonb));
end
$$;

-- ══ Dueño ════════════════════════════════════════════════════════════════════
-- Activar / quitar las notificaciones de Traspasos en tu celular
create or replace function public.tv_pago_push_guardar(p_endpoint text, p_p256dh text, p_auth text, p_dispositivo text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare u uuid := auth.uid();
begin
  if u is null then raise exception 'Sin sesión'; end if;
  if (select count(*) from public.tv_dueno_push where user_id = u and endpoint <> p_endpoint) >= 8 then
    delete from public.tv_dueno_push where id = (select id from public.tv_dueno_push where user_id = u order by creado_en limit 1);
  end if;
  insert into public.tv_dueno_push (user_id, endpoint, p256dh, auth, dispositivo)
  values (u, p_endpoint, p_p256dh, p_auth, left(coalesce(p_dispositivo, ''), 80))
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh,
    auth = excluded.auth, dispositivo = excluded.dispositivo;
  return jsonb_build_object('ok', true, 'total', (select count(*) from public.tv_dueno_push where user_id = u));
end
$$;

create or replace function public.tv_pago_push_quitar(p_endpoint text)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  delete from public.tv_dueno_push where endpoint = p_endpoint and user_id = auth.uid();
  select jsonb_build_object('ok', true);
$$;

-- Lista de accesos, ahora con cuántos celulares de ella reciben notificaciones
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
    'avisos', (select count(*) from public.tv_tram_push a where a.tramitador_id = t.id),
    'eventos', coalesce((select jsonb_agg(e order by e.creado_en desc) from (
                  select ev.tipo, ev.detalle, ev.creado_en from public.tv_tram_eventos ev
                   where ev.tramitador_id = t.id order by ev.creado_en desc limit 30) e), '[]'::jsonb)
  ) order by t.creado_en), '[]'::jsonb)
  from public.tv_tramitadores t where t.user_id = auth.uid()
$$;

-- Cambiar el enlace también apaga las notificaciones de los celulares anteriores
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
  delete from public.tv_tram_push where tramitador_id = p_id;
  perform public.tv__evento(p_id, 'enlace',
          coalesce((select nullif(dueno_nombre, '') from public.tv_tramitadores where id = p_id), 'El dueño') || ' cambió el enlace (el anterior ya no funciona)');
  return jsonb_build_object('ok', true, 'token', tk);
end
$$;

-- ── Permisos ─────────────────────────────────────────────────────────────────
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

-- ── Recordatorio diario a las 6:00 p. m. (hora de Colombia = 23:00 UTC) ──────
-- Usa el programador de Supabase (pg_cron) y pg_net para llamar a tv-secretaria.
do $$
begin
  create extension if not exists pg_cron;
  create extension if not exists pg_net with schema extensions;
  perform cron.schedule('tv-recordatorio-diario', '0 23 * * *', $cron$
    select net.http_post(
      url := 'https://llyovzgwdqoeunvyczcy.supabase.co/functions/v1/tv-secretaria',
      headers := jsonb_build_object('Content-Type', 'application/json',
        'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImxseW92emd3ZHFvZXVudnljemN5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTA0MzUzNjcsImV4cCI6MjEwNjAxMTM2N30.g1DgUdTGPHDz8HEI1Kgv4SOJ13zyOwOfcAp8Ak2BRGQ'),
      body := jsonb_build_object('accion', 'diario', 'secreto', (select valor from public.tv_push_config where clave = 'cron')),
      timeout_milliseconds := 30000)
  $cron$);
  raise notice 'Recordatorio diario programado: todos los días a las 6:00 p. m.';
exception when others then
  raise warning 'No se pudo programar el recordatorio diario (%). Activa pg_cron y pg_net en Database → Extensions y vuelve a ejecutar este archivo.', sqlerrm;
end
$$;

-- Verificación: 4 tablas con RLS (true) y si quedó programado el recordatorio.
select relname as tabla, relrowsecurity as rls from pg_class
 where relname in ('tv_tram_push', 'tv_dueno_push', 'tv_push_log', 'tv_push_config') and relkind = 'r' order by 1;
select coalesce((select 'Recordatorio diario activo (6:00 p. m.)' from pg_extension where extname = 'pg_cron'),
                'Recordatorio diario: falta activar pg_cron') as recordatorio;
