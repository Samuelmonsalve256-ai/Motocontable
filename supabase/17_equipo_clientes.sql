-- ════════════════════════════════════════════════════════════════════════════
-- MotoContable · 17_equipo_clientes.sql  (FASE 21: mensaje al equipo y clientes del equipo)
--
-- Solo AGREGA cosas nuevas. No borra ni cambia ninguno de tus datos.
-- Se puede ejecutar más de una vez sin problema.
-- Requiere haber ejecutado antes 11, 15 y 16.
--
--   1. "aviso" en la configuración del equipo: el mensaje fijo que escribes para todos.
--   2. Tabla mc_clientes_equipo: los clientes que cada persona está atendiendo.
--      - Cada persona ve y cambia SOLO sus propios clientes.
--      - Tú (el dueño) ves los de todos.
--      - Los compañeros solo saben que "Luis tiene un cliente para esta moto":
--        nunca el nombre ni el teléfono del cliente de otro.
-- ════════════════════════════════════════════════════════════════════════════

begin;

-- ── 1. Mensaje al equipo ────────────────────────────────────────────────────
alter table public.mc_config_equipo add column if not exists aviso jsonb;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'mc_config_equipo_aviso_ok') then
    alter table public.mc_config_equipo add constraint mc_config_equipo_aviso_ok
      check (aviso is null or (jsonb_typeof(aviso) = 'object' and length(aviso::text) < 2000));
  end if;
end $$;

-- ── 2. Clientes que atiende cada persona ────────────────────────────────────
create table if not exists public.mc_clientes_equipo (
  empresa_id  uuid        not null references auth.users(id) on delete cascade,
  id          text        not null check (id ~ '^[A-Za-z0-9_-]{6,40}$'),
  miembro_id  uuid        not null references public.mc_equipo(id) on delete cascade,
  coleccion   text        not null check (coleccion in ('motos','carros')),
  vehiculo_id text        not null check (length(vehiculo_id) between 1 and 80),
  cliente     text        not null check (length(cliente) between 1 and 80),
  telefono    text        not null default '' check (telefono ~ '^[0-9 +()-]{0,30}$'),
  nota        text        not null default '' check (length(nota) <= 300),
  estado      text        not null default 'activo' check (estado in ('activo','vendido','perdido')),
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now(),
  primary key (empresa_id, id)
);
create index if not exists mc_clientes_equipo_veh on public.mc_clientes_equipo (empresa_id, coleccion, vehiculo_id);

alter table public.mc_clientes_equipo enable row level security;
drop policy if exists mc_clientes_equipo_ver    on public.mc_clientes_equipo;
drop policy if exists mc_clientes_equipo_borrar on public.mc_clientes_equipo;
-- Ver: el dueño todos; cada persona solo los suyos
create policy mc_clientes_equipo_ver on public.mc_clientes_equipo for select to authenticated
  using (empresa_id = (select auth.uid()) or miembro_id = (select public.mc_mi_miembro()));
-- Borrar: el dueño cualquiera; cada persona los suyos
create policy mc_clientes_equipo_borrar on public.mc_clientes_equipo for delete to authenticated
  using (empresa_id = (select auth.uid()) or miembro_id = (select public.mc_mi_miembro()));

revoke all on public.mc_clientes_equipo from anon;
grant select, delete on public.mc_clientes_equipo to authenticated;
revoke insert, update on public.mc_clientes_equipo from authenticated;

-- Guardar (crear o cambiar) un cliente propio. Solo para vehículos que están en el inventario.
create or replace function public.mc_cliente_guardar(p_id text, p_coleccion text, p_vehiculo_id text,
  p_cliente text, p_telefono text, p_nota text, p_estado text)
returns void language plpgsql security definer set search_path = public as $$
declare v_emp uuid := public.mc_mi_empresa(); v_mi uuid := public.mc_mi_miembro(); v_dueno uuid; v_col text; v_veh text;
begin
  if v_emp is null or v_mi is null then raise exception 'No haces parte de un equipo'; end if;
  select miembro_id, coleccion, vehiculo_id into v_dueno, v_col, v_veh from public.mc_clientes_equipo where empresa_id = v_emp and id = p_id;
  if v_dueno is not null and v_dueno <> v_mi then raise exception 'Ese cliente es de otra persona'; end if;
  -- Un cliente nuevo (o cambiado de vehículo) solo para lo que está en el inventario.
  -- Uno que ya existía se puede seguir actualizando aunque el vehículo ya se haya vendido.
  if (v_dueno is null or v_col is distinct from p_coleccion or v_veh is distinct from p_vehiculo_id)
     and not exists (select 1 from public.mc_inventario_equipo where empresa_id = v_emp and coleccion = p_coleccion and id = p_vehiculo_id) then
    raise exception 'Ese vehículo ya no está en el inventario';
  end if;
  insert into public.mc_clientes_equipo (empresa_id, id, miembro_id, coleccion, vehiculo_id, cliente, telefono, nota, estado)
  values (v_emp, p_id, v_mi, p_coleccion, p_vehiculo_id, btrim(coalesce(p_cliente, '')), btrim(coalesce(p_telefono, '')), btrim(coalesce(p_nota, '')), coalesce(p_estado, 'activo'))
  on conflict (empresa_id, id) do update set
    coleccion = excluded.coleccion, vehiculo_id = excluded.vehiculo_id, cliente = excluded.cliente,
    telefono = excluded.telefono, nota = excluded.nota, estado = excluded.estado, actualizado = now();
end $$;

-- Quién está atendiendo cada vehículo (sin datos del cliente). La usan el equipo y el dueño.
create or replace function public.mc_equipo_ocupados()
returns table (coleccion text, vehiculo_id text, miembro_id uuid, clientes int)
language sql stable security definer set search_path = public as $$
  select c.coleccion, c.vehiculo_id, c.miembro_id, count(*)::int
    from public.mc_clientes_equipo c
   where c.estado = 'activo'
     and c.empresa_id = coalesce(public.mc_mi_empresa(), (select auth.uid()))
   group by c.coleccion, c.vehiculo_id, c.miembro_id
$$;

do $$
declare f text;
begin
  foreach f in array array['mc_cliente_guardar(text,text,text,text,text,text,text)','mc_equipo_ocupados()'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- Tiempo real: el dueño ve al instante cuando alguien anota un cliente
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'mc_clientes_equipo') then
    alter publication supabase_realtime add table public.mc_clientes_equipo;
  end if;
end $$;

commit;

-- Comprobación: debe mostrar 3 filas (aviso, mc_clientes_equipo y mc_cliente_guardar)
select 'aviso' as nuevo from information_schema.columns where table_schema = 'public' and table_name = 'mc_config_equipo' and column_name = 'aviso'
union all select 'mc_clientes_equipo' from information_schema.tables where table_schema = 'public' and table_name = 'mc_clientes_equipo'
union all select 'mc_cliente_guardar' from pg_proc where proname = 'mc_cliente_guardar';
