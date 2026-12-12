-- ════════════════════════════════════════════════════════════════════════════
-- MotoContable · 16_privacidad_equipo.sql  (FASE 20: cerrar lo que el equipo no debe ver)
--
-- No borra ningún dato. Solo cambia QUIÉN puede leer qué. Se puede ejecutar
-- más de una vez. Requiere 11_equipo.sql (y mejor si ya corriste 13 y 15).
--
--   1. FOTOS: tu equipo solo puede ver las fotos de los vehículos que están en
--      el inventario. Ya no puede ver (ni listar) los comprobantes de pago de
--      las cuentas cobradas, las fotos de tus metas ni ninguna otra foto tuya.
--   2. COMISIONES: cada persona del equipo ve las comisiones de todos (para el
--      ranking), pero el PRECIO de cada venta solo lo ve en las suyas. Si hay
--      una meta por dinero vendido, ve el total del mes de cada compañero, no
--      venta por venta.
--   3. FOTO DE PERFIL: cada persona puede volver a sus iniciales cuando quiera
--      (eso no necesita tu aprobación).
-- ════════════════════════════════════════════════════════════════════════════

begin;

-- El campo existe desde 13_metas_valor.sql; si no lo corriste, se agrega vacío
alter table public.mc_comisiones add column if not exists valor numeric not null default 0;
-- Por si aún no corriste 15_perfiles_equipo.sql (se agregan vacías; no cambian nada)
alter table public.mc_equipo add column if not exists foto_pendiente text not null default '' check (length(foto_pendiente) <= 300);
alter table public.mc_equipo add column if not exists foto_pedida    timestamptz;
alter table public.mc_equipo add column if not exists eliminado      timestamptz;

-- ── 1. Fotos de vehículos: solo las que están en el inventario del equipo ──
create or replace function public.mc_foto_del_inventario(p_nombre text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.mc_inventario_equipo i
     where i.empresa_id = public.mc_mi_empresa()
       and (i.data->>'foto' = 'sb:' || p_nombre
            or (jsonb_typeof(i.data->'fotos') = 'array' and i.data->'fotos' ? ('sb:' || p_nombre)))
  )
$$;
revoke execute on function public.mc_foto_del_inventario(text) from public, anon;
grant execute on function public.mc_foto_del_inventario(text) to authenticated;

drop policy if exists mc_fotos_ver_equipo on storage.objects;
create policy mc_fotos_ver_equipo on storage.objects for select to authenticated
  using (bucket_id = 'fotos'
         and (storage.foldername(name))[1] = public.mc_mi_empresa()::text
         and public.mc_foto_del_inventario(name));

-- ── 2. Comisiones: la tabla completa solo la lee el dueño ──
drop policy if exists mc_comisiones_ver on public.mc_comisiones;
create policy mc_comisiones_ver on public.mc_comisiones for select to authenticated
  using (empresa_id = (select auth.uid()));

-- El equipo las lee por aquí: el precio solo de las propias
create or replace function public.mc_equipo_comisiones(p_desde date)
returns table (id text, miembro_id uuid, tipo text, fecha date, vehiculo text, placa text,
               comision numeric, solicitud_id uuid, creado timestamptz, valor numeric)
language sql stable security definer set search_path = public as $$
  select c.id, c.miembro_id, c.tipo, c.fecha, c.vehiculo, c.placa, c.comision, c.solicitud_id, c.creado,
         case when c.miembro_id = public.mc_mi_miembro() then c.valor else null end
    from public.mc_comisiones c
   where c.empresa_id = public.mc_mi_empresa() and c.fecha >= p_desde
$$;

-- Total vendido por persona y mes: solo si el dueño tiene una meta por dinero vendido
create or replace function public.mc_equipo_valor_mes(p_desde date)
returns table (miembro_id uuid, mes text, total numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_emp uuid := public.mc_mi_empresa(); v_hay boolean := false;
begin
  if v_emp is null then return; end if;
  begin
    execute 'select exists (select 1 from public.mc_config_equipo c, jsonb_array_elements(coalesce(c.metas, ''[]''::jsonb)) m
              where c.empresa_id = $1 and m->>''medida'' = ''valor'')' into v_hay using v_emp;
  exception when undefined_column then v_hay := false;
  end;
  if not v_hay then return; end if;
  return query
    select c.miembro_id, to_char(c.fecha, 'YYYY-MM'), sum(c.valor)
      from public.mc_comisiones c
     where c.empresa_id = v_emp and c.fecha >= p_desde and c.tipo = 'venta'
     group by c.miembro_id, to_char(c.fecha, 'YYYY-MM');
end $$;

-- ── 3. Volver a las iniciales (sin aprobación) ──
create or replace function public.mc_mi_foto_quitar()
returns void language sql security definer set search_path = public as $$
  update public.mc_equipo set foto = '', foto_pendiente = '', foto_pedida = null
   where user_id = auth.uid() and activo
$$;

do $$
declare f text;
begin
  foreach f in array array['mc_equipo_comisiones(date)','mc_equipo_valor_mes(date)','mc_mi_foto_quitar()'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

commit;

-- Comprobación: deben salir las 3 funciones nuevas
select proname from pg_proc
 where pronamespace = 'public'::regnamespace and proname in ('mc_equipo_comisiones', 'mc_equipo_valor_mes', 'mc_mi_foto_quitar')
 order by proname;
