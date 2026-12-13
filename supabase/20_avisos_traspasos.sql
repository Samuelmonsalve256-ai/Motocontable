-- ════════════════════════════════════════════════════════════════════════════
-- Traspasos · 20_avisos_traspasos.sql
-- Más notificaciones de Traspasos (necesita 19_avisos_secretaria.sql).
--
--  • Resumen de la mañana: a la hora que elijas (por defecto 7:00 a. m.) te
--    llega un resumen con tus trámites atrasados, los que vuelven de "en espera",
--    los vehículos recibidos de MotoContable y los pagos sin confirmar.
--  • Llegó un vehículo: cuando MotoContable te envía un vehículo para traspaso,
--    te llega una notificación al momento.
--  • Solo lee tus trámites (mc_registros) desde la función tv-secretaria con la
--    llave de servicio; la app no puede leer datos de otros.
--  • NO toca datos existentes. Se puede ejecutar más de una vez.
-- Instalación: supabase/LEEME.md → FASE 25.
-- ════════════════════════════════════════════════════════════════════════════

begin;

-- Tus preferencias de notificaciones
create table if not exists public.tv_dueno_config (
  user_id          uuid        primary key,
  nombre           text        not null default '' check (length(nombre) <= 60),
  resumen_activo   boolean     not null default true,
  resumen_hora     smallint    not null default 7 check (resumen_hora between 0 and 23),
  llegadas         boolean     not null default true,
  actualizado_en   timestamptz not null default now()
);
alter table public.tv_dueno_config enable row level security;
revoke all on public.tv_dueno_config from public, anon, authenticated;

-- ══ Dueño (tu sesión) ════════════════════════════════════════════════════════
create or replace function public.tv_pago_avisos_ver()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'resumen_activo', coalesce(c.resumen_activo, true),
    'resumen_hora',   coalesce(c.resumen_hora, 7),
    'llegadas',       coalesce(c.llegadas, true),
    'celulares',      (select count(*) from public.tv_dueno_push p where p.user_id = auth.uid()))
  from (select 1) x left join public.tv_dueno_config c on c.user_id = auth.uid()
$$;

create or replace function public.tv_pago_avisos_guardar(p_resumen boolean, p_hora integer, p_llegadas boolean, p_nombre text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Sin sesión'; end if;
  if p_hora is null or p_hora < 0 or p_hora > 23 then raise exception 'Hora no válida'; end if;
  insert into public.tv_dueno_config (user_id, nombre, resumen_activo, resumen_hora, llegadas, actualizado_en)
  values (auth.uid(), left(coalesce(p_nombre, ''), 60), coalesce(p_resumen, true), p_hora, coalesce(p_llegadas, true), now())
  on conflict (user_id) do update set nombre = excluded.nombre, resumen_activo = excluded.resumen_activo,
    resumen_hora = excluded.resumen_hora, llegadas = excluded.llegadas, actualizado_en = now();
  return jsonb_build_object('ok', true);
end
$$;

-- ══ Interno ══════════════════════════════════════════════════════════════════
-- Fecha 'YYYY-MM-DD' segura (null si no es válida)
create or replace function public.tv__fecha(p text)
returns date
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p is null or p !~ '^\d{4}-\d{2}-\d{2}$' then return null; end if;
  return p::date;
exception when others then return null;
end
$$;

-- El resumen de un usuario (lo mismo que ves en "Hoy")
create or replace function public.tv__resumen(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with hoy as (select (now() at time zone 'America/Bogota')::date as d),
  pend as (
    select r.data, public.tv__fecha(r.data->>'fecha') as f, public.tv__fecha(r.data->>'esperaHasta') as espera
      from public.mc_registros r
     where r.user_id = p_user and r.coleccion = 'traspasos' and r.deleted_at is null
       and coalesce(r.data->>'estado', '') = 'Pendiente'),
  calc as (
    select data, (select d from hoy) - f as dias, espera,
           espera is not null and espera > (select d from hoy) as en_espera,
           espera = (select d from hoy) as vuelve_hoy
      from pend)
  select jsonb_build_object(
    'user_id', p_user,
    'nombre', coalesce((select nullif(nombre, '') from public.tv_dueno_config where user_id = p_user), ''),
    'pendientes', (select count(*) from calc),
    'urgentes', (select count(*) from calc where not en_espera and dias >= 30),
    'alerta', (select count(*) from calc where not en_espera and dias between 15 and 29),
    'espera', (select count(*) from calc where en_espera),
    'top', coalesce((select jsonb_agg(placa) from (
        select upper(coalesce(nullif(data->>'placa', ''), '—')) as placa from calc
         where not en_espera and dias >= 30 order by dias desc limit 3) t), '[]'::jsonb),
    'vuelven', coalesce((select jsonb_agg(jsonb_build_object('placa', upper(coalesce(data->>'placa', '')), 'motivo', left(coalesce(data->>'esperaMotivo', ''), 60)))
        from calc where vuelve_hoy), '[]'::jsonb),
    'borradores', (select count(*) from public.mc_registros b
        where b.user_id = p_user and b.coleccion = 'traspasos_borradores' and b.deleted_at is null
          and coalesce((b.data->>'eliminado')::text, 'false') <> 'true'),
    'pagos', (select count(*) from public.tv_pagos p where p.user_id = p_user and p.estado = 'pendiente'))
$$;

-- ══ Servidor (solo la función tv-secretaria) ═════════════════════════════════
-- Resúmenes que tocan en esta hora (hora de Colombia)
create or replace function public.tv_srv_resumenes(p_secreto text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare h integer := extract(hour from now() at time zone 'America/Bogota');
begin
  if p_secreto is null or p_secreto <> (select valor from public.tv_push_config where clave = 'cron') then
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object('ok', true, 'hoy', to_char(now() at time zone 'America/Bogota', 'YYYY-MM-DD'), 'hora', h,
    'lista', coalesce((select jsonb_agg(public.tv__resumen(u.user_id)) from (
        select distinct p.user_id from public.tv_dueno_push p
          left join public.tv_dueno_config c on c.user_id = p.user_id
         where coalesce(c.resumen_activo, true) and coalesce(c.resumen_hora, 7) = h) u), '[]'::jsonb));
end
$$;

-- Tu resumen ahora mismo (botón "Probar resumen")
create or replace function public.tv_srv_resumen_uno(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$ select public.tv__resumen(p_user) $$;

-- Un vehículo recibido de MotoContable (para la notificación "Llegó un vehículo")
create or replace function public.tv_srv_llegada(p_secreto text, p_user uuid, p_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select case when p_secreto is null or p_secreto <> (select valor from public.tv_push_config where clave = 'cron')
              then jsonb_build_object('ok', false)
         else coalesce((select jsonb_build_object('ok', true, 'data', r.data,
                  'llegadas', coalesce((select c.llegadas from public.tv_dueno_config c where c.user_id = p_user), true))
                from public.mc_registros r
               where r.user_id = p_user and r.coleccion = 'traspasos_borradores' and r.id = p_id and r.deleted_at is null),
              jsonb_build_object('ok', true, 'data', null)) end
$$;

-- ── Al llegar un vehículo de MotoContable: llama a tv-secretaria ─────────────
-- Nunca bloquea el guardado: si algo falla, solo se omite la notificación.
create or replace function public.tv__al_llegar()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.coleccion <> 'traspasos_borradores' or new.deleted_at is not null then return null; end if;
  if tg_op = 'UPDATE' and old.deleted_at is null then return null; end if;
  if not exists (select 1 from public.tv_dueno_push where user_id = new.user_id) then return null; end if;
  begin
    perform net.http_post(
      url := 'https://llyovzgwdqoeunvyczcy.supabase.co/functions/v1/tv-secretaria',
      headers := jsonb_build_object('Content-Type', 'application/json',
        'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImxseW92emd3ZHFvZXVudnljemN5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTA0MzUzNjcsImV4cCI6MjEwNjAxMTM2N30.g1DgUdTGPHDz8HEI1Kgv4SOJ13zyOwOfcAp8Ak2BRGQ'),
      body := jsonb_build_object('accion', 'llegada', 'secreto', (select valor from public.tv_push_config where clave = 'cron'),
                                 'user_id', new.user_id, 'id', new.id),
      timeout_milliseconds := 20000);
  exception when others then null;
  end;
  return null;
end
$$;
revoke all on function public.tv__al_llegar() from public, anon, authenticated;

drop trigger if exists tv_al_llegar on public.mc_registros;
create trigger tv_al_llegar after insert or update of deleted_at on public.mc_registros
  for each row when (new.coleccion = 'traspasos_borradores') execute function public.tv__al_llegar();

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

-- ── Resumen de la mañana: revisa cada hora a quién le toca ──────────────────
do $$
begin
  create extension if not exists pg_cron;
  create extension if not exists pg_net with schema extensions;
  perform cron.schedule('tv-resumen-manana', '3 * * * *', $cron$
    select net.http_post(
      url := 'https://llyovzgwdqoeunvyczcy.supabase.co/functions/v1/tv-secretaria',
      headers := jsonb_build_object('Content-Type', 'application/json',
        'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImxseW92emd3ZHFvZXVudnljemN5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTA0MzUzNjcsImV4cCI6MjEwNjAxMTM2N30.g1DgUdTGPHDz8HEI1Kgv4SOJ13zyOwOfcAp8Ak2BRGQ'),
      body := jsonb_build_object('accion', 'resumen', 'secreto', (select valor from public.tv_push_config where clave = 'cron')),
      timeout_milliseconds := 30000)
  $cron$);
  raise notice 'Resumen de la mañana programado.';
exception when others then
  raise warning 'No se pudo programar el resumen de la mañana (%). Activa pg_cron y pg_net en Database → Extensions y vuelve a ejecutar este archivo.', sqlerrm;
end
$$;

-- Verificación
select relname as tabla, relrowsecurity as rls from pg_class where relname = 'tv_dueno_config' and relkind = 'r';
select coalesce((select 'Resumen de la mañana activo' from pg_extension where extname = 'pg_cron'),
                'Resumen de la mañana: falta activar pg_cron') as resumen,
       coalesce((select 'Aviso de vehículos recibidos activo' from pg_extension where extname = 'pg_net'),
                'Aviso de vehículos recibidos: falta activar pg_net') as llegadas;
