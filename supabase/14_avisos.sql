-- ════════════════════════════════════════════════════════════════════════════
-- MotoContable · 14_avisos.sql  (FASE 17: notificaciones al celular)
--
-- Solo AGREGA tablas nuevas para enviar notificaciones al celular aunque la
-- app esté cerrada. No cambia ni borra nada. Se puede ejecutar más de una vez.
-- Requiere 11_equipo.sql. Después hay que instalar la función "mc-push"
-- (supabase/functions/mc-push/index.ts): ver LEEME.md → FASE 17.
--
--   mc_push_suscripciones : los celulares que aceptaron recibir avisos (cada
--                           persona ve y borra solo los suyos)
--   mc_push_config        : las llaves de envío (las crea sola la función;
--                           nadie de la app puede leerlas)
--   mc_push_log           : evita avisos repetidos (solo la función lo usa)
-- ════════════════════════════════════════════════════════════════════════════

begin;

create table if not exists public.mc_push_suscripciones (
  id          uuid        primary key default gen_random_uuid(),
  user_id     uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  endpoint    text        not null unique check (length(endpoint) between 10 and 1000),
  p256dh      text        not null check (length(p256dh) between 10 and 300),
  auth        text        not null check (length(auth) between 4 and 100),
  dispositivo text        not null default '' check (length(dispositivo) <= 120),
  prefs       jsonb       not null default '{}' check (jsonb_typeof(prefs) = 'object' and length(prefs::text) < 2000),
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now()
);
create index if not exists mc_push_suscripciones_user_idx on public.mc_push_suscripciones (user_id);
alter table public.mc_push_suscripciones enable row level security;
drop policy if exists mc_push_ver on public.mc_push_suscripciones;
drop policy if exists mc_push_borrar on public.mc_push_suscripciones;
create policy mc_push_ver on public.mc_push_suscripciones for select to authenticated using (user_id = (select auth.uid()));
create policy mc_push_borrar on public.mc_push_suscripciones for delete to authenticated using (user_id = (select auth.uid()));
revoke all on public.mc_push_suscripciones from anon;
grant select, delete on public.mc_push_suscripciones to authenticated;

-- Registrar este celular (si el mismo celular estaba con otra cuenta, pasa a la tuya)
create or replace function public.mc_push_registrar(p_endpoint text, p_p256dh text, p_auth text, p_dispositivo text, p_prefs jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Debes iniciar sesión'; end if;
  delete from public.mc_push_suscripciones where endpoint = p_endpoint and user_id <> auth.uid();
  insert into public.mc_push_suscripciones (user_id, endpoint, p256dh, auth, dispositivo, prefs)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, left(coalesce(p_dispositivo, ''), 120), coalesce(p_prefs, '{}'))
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth, dispositivo = excluded.dispositivo,
    prefs = excluded.prefs, actualizado = now();
end $$;
revoke execute on function public.mc_push_registrar(text, text, text, text, jsonb) from public, anon;
grant execute on function public.mc_push_registrar(text, text, text, text, jsonb) to authenticated;

-- Solo la función de envío (con su llave de servicio) usa estas dos
create table if not exists public.mc_push_config (clave text primary key, valor text not null);
create table if not exists public.mc_push_log (clave text primary key, enviado timestamptz not null default now());
alter table public.mc_push_config enable row level security;
alter table public.mc_push_log enable row level security;
revoke all on public.mc_push_config, public.mc_push_log from anon, authenticated;

commit;

-- Comprobación: debe mostrar 3 tablas con RLS activado
select tablename, rowsecurity from pg_tables
 where schemaname = 'public' and tablename in ('mc_push_suscripciones', 'mc_push_config', 'mc_push_log')
 order by tablename;
