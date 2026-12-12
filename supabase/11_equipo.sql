-- ════════════════════════════════════════════════════════════════════════════
-- MotoContable · 11_equipo.sql  (FASE 14: equipo de trabajo)
--
-- Agrega el equipo (ayudantes) SIN tocar ninguna tabla ni dato existente.
-- Se puede ejecutar más de una vez sin problema.
--
-- Seguridad, en pocas palabras:
--   • Tus datos (mc_registros) siguen siendo SOLO tuyos. Un ayudante nunca
--     puede leerlos: no hay ninguna regla que se lo permita.
--   • La base de datos arma sola un "inventario para el equipo" con lo que el
--     equipo puede ver (foto, nombre, modelo, placa, papeles...). Sin precios,
--     sin gastos y sin ganancias.
--   • Las solicitudes de venta y de compra solo las puede aprobar el dueño.
--   • Los sueldos NO están aquí: viven en tus datos privados.
--
--   mc_equipo            : las personas del equipo (nombre, correo, foto...)
--   mc_config_equipo     : tramos de comisión (los ve el equipo)
--   mc_inventario_equipo : copia sin valores de motos y carros (la llena un disparador)
--   mc_solicitudes       : solicitudes de venta y de compra
--   mc_comisiones        : comisiones ganadas por cada persona (las ve el equipo)
--   bucket 'equipo'      : fotos de perfil
-- ════════════════════════════════════════════════════════════════════════════

begin;

-- ── Personas del equipo ─────────────────────────────────────────────────────
create table if not exists public.mc_equipo (
  id         uuid        primary key default gen_random_uuid(),
  empresa_id uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  user_id    uuid        unique references auth.users(id) on delete set null,
  email      text        not null check (email = lower(email) and length(email) between 3 and 200),
  nombre     text        not null check (length(nombre) between 1 and 80),
  cargo      text        not null default '' check (length(cargo) <= 60),
  telefono   text        not null default '' check (length(telefono) <= 30),
  color      text        not null default '' check (length(color) <= 20),
  foto       text        not null default '' check (length(foto) <= 300),
  activo     boolean     not null default true,
  creado     timestamptz not null default now(),
  unido_en   timestamptz,
  visto_en   timestamptz,
  unique (empresa_id, email)
);
create index if not exists mc_equipo_empresa_idx on public.mc_equipo (empresa_id);
create index if not exists mc_equipo_email_idx   on public.mc_equipo (email);

-- Empresa de la persona que está usando la app (si es del equipo y está activa)
create or replace function public.mc_mi_empresa()
returns uuid language sql stable security definer set search_path = public as $$
  select empresa_id from public.mc_equipo where user_id = auth.uid() and activo limit 1
$$;
-- Ficha del miembro que está usando la app
create or replace function public.mc_mi_miembro()
returns uuid language sql stable security definer set search_path = public as $$
  select id from public.mc_equipo where user_id = auth.uid() and activo limit 1
$$;

-- ¿Quién soy? Al primer inicio de sesión de un ayudante, se enlaza su cuenta
-- con la ficha que el dueño creó con el mismo correo.
create or replace function public.mc_mi_rol()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid   uuid := auth.uid();
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  m       public.mc_equipo%rowtype;
begin
  if v_uid is null then return jsonb_build_object('rol', 'ninguno'); end if;
  select * into m from public.mc_equipo where user_id = v_uid limit 1;
  if not found and v_email <> '' then
    -- Enlazar por correo (solo fichas sin cuenta, de otra persona que no sea él mismo)
    update public.mc_equipo set user_id = v_uid, unido_en = now()
     where email = v_email and user_id is null and empresa_id <> v_uid
     returning * into m;
  end if;
  if m.id is null then return jsonb_build_object('rol', 'dueno'); end if;
  if not m.activo then return jsonb_build_object('rol', 'inactivo', 'nombre', m.nombre); end if;
  return jsonb_build_object('rol', 'ayudante', 'empresa_id', m.empresa_id, 'miembro_id', m.id, 'nombre', m.nombre);
end $$;

-- El ayudante cambia su propia foto y teléfono (nada más)
create or replace function public.mc_mi_perfil(p_foto text, p_telefono text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.mc_equipo
     set foto = left(coalesce(p_foto, foto), 300), telefono = left(coalesce(p_telefono, telefono), 30)
   where user_id = auth.uid() and activo;
end $$;

-- "Visto por última vez"
create or replace function public.mc_visto()
returns void language sql security definer set search_path = public as $$
  update public.mc_equipo set visto_en = now() where user_id = auth.uid() and activo
$$;

alter table public.mc_equipo enable row level security;
drop policy if exists mc_equipo_ver     on public.mc_equipo;
drop policy if exists mc_equipo_crear   on public.mc_equipo;
drop policy if exists mc_equipo_cambiar on public.mc_equipo;
drop policy if exists mc_equipo_borrar  on public.mc_equipo;
create policy mc_equipo_ver on public.mc_equipo for select to authenticated
  using (empresa_id = (select auth.uid()) or empresa_id = (select public.mc_mi_empresa()));
create policy mc_equipo_crear on public.mc_equipo for insert to authenticated
  with check (empresa_id = (select auth.uid()));
create policy mc_equipo_cambiar on public.mc_equipo for update to authenticated
  using (empresa_id = (select auth.uid())) with check (empresa_id = (select auth.uid()));
create policy mc_equipo_borrar on public.mc_equipo for delete to authenticated
  using (empresa_id = (select auth.uid()));

-- ── Configuración que ve el equipo (tramos de comisión) ─────────────────────
create table if not exists public.mc_config_equipo (
  empresa_id    uuid        primary key default auth.uid() references auth.users(id) on delete cascade,
  empresa       text        not null default '' check (length(empresa) <= 80),
  dueno         text        not null default '' check (length(dueno) <= 80),
  tramos_venta  jsonb       not null default '[]' check (jsonb_typeof(tramos_venta) = 'array'),
  tramos_compra jsonb       not null default '[]' check (jsonb_typeof(tramos_compra) = 'array'),
  actualizado   timestamptz not null default now()
);
alter table public.mc_config_equipo enable row level security;
drop policy if exists mc_config_equipo_ver     on public.mc_config_equipo;
drop policy if exists mc_config_equipo_escribir on public.mc_config_equipo;
create policy mc_config_equipo_ver on public.mc_config_equipo for select to authenticated
  using (empresa_id = (select auth.uid()) or empresa_id = (select public.mc_mi_empresa()));
create policy mc_config_equipo_escribir on public.mc_config_equipo for all to authenticated
  using (empresa_id = (select auth.uid())) with check (empresa_id = (select auth.uid()));

-- ── Inventario para el equipo (SIN valores) ─────────────────────────────────
create table if not exists public.mc_inventario_equipo (
  empresa_id  uuid        not null references auth.users(id) on delete cascade,
  coleccion   text        not null check (coleccion in ('motos','carros')),
  id          text        not null,
  data        jsonb       not null,
  actualizado timestamptz not null default now(),
  primary key (empresa_id, coleccion, id)
);
alter table public.mc_inventario_equipo enable row level security;
drop policy if exists mc_inventario_equipo_ver on public.mc_inventario_equipo;
create policy mc_inventario_equipo_ver on public.mc_inventario_equipo for select to authenticated
  using (empresa_id = (select auth.uid()) or empresa_id = (select public.mc_mi_empresa()));
-- (sin reglas de escritura: solo la llena el disparador)

-- Solo estos datos pasan al equipo. Nada de precios, gastos, notas ni vendedor.
create or replace function public.mc_inventario_limpio(d jsonb)
returns jsonb language sql immutable as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'nombre', d->'nombre', 'modelo', d->'modelo', 'color', d->'color', 'placa', d->'placa',
    'km', coalesce(d->'km', d->'ficha'->'km'), 'cilindraje', d->'cilindraje', 'tipoVehiculo', d->'tipoVehiculo',
    'foto', d->'foto', 'fotos', d->'fotos', 'fechaCompra', d->'fechaCompra',
    'soatTiene', d->'soatTiene', 'soat', d->'soat', 'tecnoTiene', d->'tecnoTiene', 'tecno', d->'tecno',
    'impuestoPago', d->'impuestoPago', 'impuesto', d->'impuesto',
    'separada', to_jsonb(coalesce(d->'separacion', 'null'::jsonb) <> 'null'::jsonb)
  ))
$$;

create or replace function public.mc_inventario_sync()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if old.coleccion in ('motos','carros') then
      delete from public.mc_inventario_equipo where empresa_id = old.user_id and coleccion = old.coleccion and id = old.id;
    end if;
    return old;
  end if;
  if new.coleccion not in ('motos','carros') then return new; end if;
  if new.deleted_at is not null then
    delete from public.mc_inventario_equipo where empresa_id = new.user_id and coleccion = new.coleccion and id = new.id;
  else
    insert into public.mc_inventario_equipo (empresa_id, coleccion, id, data, actualizado)
    values (new.user_id, new.coleccion, new.id, public.mc_inventario_limpio(new.data), now())
    on conflict (empresa_id, coleccion, id) do update set data = excluded.data, actualizado = now();
  end if;
  return new;
end $$;

drop trigger if exists mc_inventario_sync on public.mc_registros;
create trigger mc_inventario_sync
  after insert or update or delete on public.mc_registros
  for each row execute function public.mc_inventario_sync();

-- Llenar con lo que ya tienes hoy en inventario
insert into public.mc_inventario_equipo (empresa_id, coleccion, id, data, actualizado)
select user_id, coleccion, id, public.mc_inventario_limpio(data), now()
  from public.mc_registros
 where coleccion in ('motos','carros') and deleted_at is null
on conflict (empresa_id, coleccion, id) do update set data = excluded.data, actualizado = now();

-- ── Solicitudes de venta y de compra ────────────────────────────────────────
create table if not exists public.mc_solicitudes (
  id          uuid        primary key default gen_random_uuid(),
  empresa_id  uuid        not null references auth.users(id) on delete cascade,
  miembro_id  uuid        not null references public.mc_equipo(id) on delete cascade,
  tipo        text        not null check (tipo in ('venta','compra')),
  estado      text        not null default 'pendiente' check (estado in ('pendiente','aprobada','rechazada','cancelada')),
  coleccion   text        check (coleccion is null or coleccion in ('motos','carros')),
  vehiculo_id text        check (vehiculo_id is null or length(vehiculo_id) <= 200),
  datos       jsonb       not null default '{}' check (jsonb_typeof(datos) = 'object' and length(datos::text) < 20000),
  respuesta   jsonb       not null default '{}' check (jsonb_typeof(respuesta) = 'object' and length(respuesta::text) < 20000),
  creado      timestamptz not null default now(),
  respondido  timestamptz
);
create index if not exists mc_solicitudes_empresa_idx on public.mc_solicitudes (empresa_id, estado, creado desc);
alter table public.mc_solicitudes enable row level security;
drop policy if exists mc_solicitudes_ver on public.mc_solicitudes;
create policy mc_solicitudes_ver on public.mc_solicitudes for select to authenticated
  using (empresa_id = (select auth.uid()) or miembro_id = (select public.mc_mi_miembro()));
-- (sin reglas de escritura directa: todo pasa por las funciones de abajo)

-- El ayudante envía una solicitud (la empresa y quién la envía los pone la base de datos)
create or replace function public.mc_solicitar(p_tipo text, p_coleccion text, p_vehiculo_id text, p_datos jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_emp uuid := public.mc_mi_empresa(); v_mie uuid := public.mc_mi_miembro(); v_id uuid;
begin
  if v_emp is null or v_mie is null then raise exception 'No perteneces a un equipo activo'; end if;
  if p_tipo = 'venta' and not exists (select 1 from public.mc_inventario_equipo where empresa_id = v_emp and coleccion = p_coleccion and id = p_vehiculo_id) then
    raise exception 'Ese vehículo ya no está en el inventario';
  end if;
  if p_tipo = 'venta' and exists (select 1 from public.mc_solicitudes where empresa_id = v_emp and vehiculo_id = p_vehiculo_id and tipo = 'venta' and estado = 'pendiente') then
    raise exception 'Ya hay una solicitud de venta pendiente para ese vehículo';
  end if;
  insert into public.mc_solicitudes (empresa_id, miembro_id, tipo, coleccion, vehiculo_id, datos)
  values (v_emp, v_mie, p_tipo, case when p_tipo = 'venta' then p_coleccion end, case when p_tipo = 'venta' then p_vehiculo_id end, coalesce(p_datos, '{}'))
  returning id into v_id;
  return v_id;
end $$;

-- El ayudante cancela su propia solicitud mientras siga pendiente
create or replace function public.mc_solicitud_cancelar(p_id uuid)
returns void language sql security definer set search_path = public as $$
  update public.mc_solicitudes set estado = 'cancelada', respondido = now()
   where id = p_id and estado = 'pendiente' and miembro_id = public.mc_mi_miembro()
$$;

-- SOLO el dueño responde. Una solicitud ya respondida no se puede volver a cambiar.
create or replace function public.mc_solicitud_responder(p_id uuid, p_estado text, p_respuesta jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_estado not in ('aprobada','rechazada') then raise exception 'Estado no válido'; end if;
  update public.mc_solicitudes set estado = p_estado, respuesta = coalesce(p_respuesta, '{}'), respondido = now()
   where id = p_id and empresa_id = auth.uid() and estado = 'pendiente';
  if not found then raise exception 'La solicitud no existe, no es tuya o ya fue respondida'; end if;
end $$;

-- ── Comisiones ganadas (las ve todo el equipo, sin valores de la venta) ────
create table if not exists public.mc_comisiones (
  empresa_id   uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  id           text        not null check (length(id) between 1 and 200),
  miembro_id   uuid        not null references public.mc_equipo(id) on delete cascade,
  tipo         text        not null check (tipo in ('venta','compra')),
  fecha        date        not null,
  vehiculo     text        not null default '' check (length(vehiculo) <= 120),
  placa        text        not null default '' check (length(placa) <= 20),
  comision     numeric     not null default 0 check (comision >= 0),
  solicitud_id uuid,
  creado       timestamptz not null default now(),
  primary key (empresa_id, id)
);
create index if not exists mc_comisiones_fecha_idx on public.mc_comisiones (empresa_id, fecha);
alter table public.mc_comisiones enable row level security;
drop policy if exists mc_comisiones_ver      on public.mc_comisiones;
drop policy if exists mc_comisiones_escribir on public.mc_comisiones;
create policy mc_comisiones_ver on public.mc_comisiones for select to authenticated
  using (empresa_id = (select auth.uid()) or empresa_id = (select public.mc_mi_empresa()));
create policy mc_comisiones_escribir on public.mc_comisiones for all to authenticated
  using (empresa_id = (select auth.uid())) with check (empresa_id = (select auth.uid()));

-- ── Permisos ────────────────────────────────────────────────────────────────
-- Las reglas de arriba (RLS) deciden QUÉ filas; esto decide QUÉ operaciones.
revoke all on public.mc_equipo, public.mc_config_equipo, public.mc_inventario_equipo, public.mc_solicitudes, public.mc_comisiones from anon;
grant select, insert, update, delete on public.mc_equipo        to authenticated;
grant select, insert, update, delete on public.mc_config_equipo to authenticated;
grant select                         on public.mc_inventario_equipo to authenticated;
grant select                         on public.mc_solicitudes   to authenticated;
grant select, insert, update, delete on public.mc_comisiones    to authenticated;
revoke insert, update, delete on public.mc_inventario_equipo, public.mc_solicitudes from authenticated;
do $$
declare f text;
begin
  foreach f in array array['mc_mi_empresa()','mc_mi_miembro()','mc_mi_rol()','mc_mi_perfil(text,text)','mc_visto()',
    'mc_solicitar(text,text,text,jsonb)','mc_solicitud_cancelar(uuid)','mc_solicitud_responder(uuid,text,jsonb)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ── Tiempo real ─────────────────────────────────────────────────────────────
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['mc_equipo','mc_config_equipo','mc_inventario_equipo','mc_solicitudes','mc_comisiones'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

commit;

-- ── Fotos ───────────────────────────────────────────────────────────────────
-- Fotos de perfil en el bucket privado 'equipo' (carpeta = empresa).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('equipo', 'equipo', false, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

drop policy if exists mc_equipo_fotos_ver    on storage.objects;
drop policy if exists mc_equipo_fotos_subir  on storage.objects;
drop policy if exists mc_equipo_fotos_cambiar on storage.objects;
drop policy if exists mc_fotos_ver_equipo    on storage.objects;
create policy mc_equipo_fotos_ver on storage.objects for select to authenticated
  using (bucket_id = 'equipo' and ((storage.foldername(name))[1] = auth.uid()::text or (storage.foldername(name))[1] = public.mc_mi_empresa()::text));
-- El dueño sube cualquier foto de su equipo; el ayudante solo la suya (archivo que empieza por su id)
create policy mc_equipo_fotos_subir on storage.objects for insert to authenticated
  with check (bucket_id = 'equipo' and ((storage.foldername(name))[1] = auth.uid()::text
    or ((storage.foldername(name))[1] = public.mc_mi_empresa()::text and storage.filename(name) like auth.uid()::text || '%')));
create policy mc_equipo_fotos_cambiar on storage.objects for update to authenticated
  using (bucket_id = 'equipo' and ((storage.foldername(name))[1] = auth.uid()::text
    or ((storage.foldername(name))[1] = public.mc_mi_empresa()::text and storage.filename(name) like auth.uid()::text || '%')));
-- El equipo puede VER las fotos de los vehículos (solo verlas, no cambiarlas)
create policy mc_fotos_ver_equipo on storage.objects for select to authenticated
  using (bucket_id = 'fotos' and (storage.foldername(name))[1] = public.mc_mi_empresa()::text);

-- Comprobación: debe mostrar 5 tablas con RLS activado
select tablename, rowsecurity from pg_tables
 where schemaname = 'public' and tablename in ('mc_equipo','mc_config_equipo','mc_inventario_equipo','mc_solicitudes','mc_comisiones')
 order by tablename;
