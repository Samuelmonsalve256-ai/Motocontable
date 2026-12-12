-- ════════════════════════════════════════════════════════════════════════════
-- MotoContable · 15_perfiles_equipo.sql  (FASE 18: perfiles del equipo más seguros)
--
-- Solo AGREGA columnas y reglas. No borra ninguna persona, comisión ni dato.
-- Se puede ejecutar más de una vez. Requiere 11_equipo.sql.
--
--   • Foto con permiso: la primera foto la pone la persona; para cambiarla
--     después, la foto nueva queda "por aprobar" hasta que el dueño la acepte.
--     El dueño la puede cambiar cuando quiera.
--   • Eliminar del equipo: la persona pierde todo el acceso al instante, pero
--     sus comisiones y su historial se conservan (y se puede restaurar).
--   • Cada persona del equipo ve de sus compañeros solo nombre, cargo, color
--     y foto. Ya no ve sus correos ni sus celulares.
--   • La base de datos revisa que la foto sea una foto de la app y que el
--     celular sea un número.
-- ════════════════════════════════════════════════════════════════════════════

begin;

alter table public.mc_equipo add column if not exists foto_pendiente text not null default '' check (length(foto_pendiente) <= 300);
alter table public.mc_equipo add column if not exists foto_pedida    timestamptz;
alter table public.mc_equipo add column if not exists eliminado      timestamptz;

-- Empresa y ficha de quien usa la app: solo si está activo y no fue eliminado
create or replace function public.mc_mi_empresa()
returns uuid language sql stable security definer set search_path = public as $$
  select empresa_id from public.mc_equipo where user_id = auth.uid() and activo and eliminado is null limit 1
$$;
create or replace function public.mc_mi_miembro()
returns uuid language sql stable security definer set search_path = public as $$
  select id from public.mc_equipo where user_id = auth.uid() and activo and eliminado is null limit 1
$$;

-- ¿Quién soy? (igual que antes, y ahora sabe si la persona fue eliminada)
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
    update public.mc_equipo set user_id = v_uid, unido_en = now()
     where email = v_email and user_id is null and empresa_id <> v_uid and eliminado is null
     returning * into m;
  end if;
  if m.id is null then return jsonb_build_object('rol', 'dueno'); end if;
  if m.eliminado is not null then return jsonb_build_object('rol', 'eliminado', 'nombre', m.nombre); end if;
  if not m.activo then return jsonb_build_object('rol', 'inactivo', 'nombre', m.nombre); end if;
  return jsonb_build_object('rol', 'ayudante', 'empresa_id', m.empresa_id, 'miembro_id', m.id, 'nombre', m.nombre);
end $$;

-- La persona del equipo cambia su celular y su foto.
--   Celular: solo números, espacios, +, -, ( ).
--   Foto: solo una foto subida por la app a su propia carpeta.
--   Si ya tenía foto, la nueva queda por aprobar del dueño.
create or replace function public.mc_mi_perfil(p_foto text, p_telefono text)
returns void language plpgsql security definer set search_path = public as $$
declare m public.mc_equipo%rowtype;
begin
  select * into m from public.mc_equipo where user_id = auth.uid() and activo and eliminado is null limit 1;
  if m.id is null then raise exception 'No perteneces a un equipo activo'; end if;
  if p_telefono is not null then
    if btrim(p_telefono) !~ '^[0-9 +()-]{0,30}$' then raise exception 'Escribe solo el número de celular'; end if;
    update public.mc_equipo set telefono = btrim(p_telefono) where id = m.id;
  end if;
  if p_foto is not null then
    if p_foto !~ ('^eq:' || m.empresa_id::text || '/' || auth.uid()::text || '-[A-Za-z0-9]{8,64}\.jpg$') then
      raise exception 'Foto no válida';
    end if;
    if coalesce(m.foto, '') = '' then
      update public.mc_equipo set foto = p_foto, foto_pendiente = '', foto_pedida = null where id = m.id;
    elsif p_foto <> m.foto then
      update public.mc_equipo set foto_pendiente = p_foto, foto_pedida = now() where id = m.id;
    end if;
  end if;
end $$;

-- La persona retira su pedido de foto nueva
create or replace function public.mc_mi_foto_cancelar()
returns void language sql security definer set search_path = public as $$
  update public.mc_equipo set foto_pendiente = '', foto_pedida = null
   where user_id = auth.uid() and activo and eliminado is null
$$;

-- Compañeros: solo nombre, cargo, color, foto y si está en línea.
-- Su propio celular y su foto por aprobar solo los ve cada uno.
create or replace function public.mc_equipo_companeros()
returns table (id uuid, user_id uuid, nombre text, cargo text, color text, foto text, activo boolean,
               unido_en timestamptz, visto_en timestamptz, telefono text, foto_pendiente text, foto_pedida timestamptz)
language sql stable security definer set search_path = public as $$
  select e.id, e.user_id, e.nombre, e.cargo, e.color, e.foto, e.activo, e.unido_en, e.visto_en,
         case when e.user_id = auth.uid() then e.telefono else '' end,
         case when e.user_id = auth.uid() then e.foto_pendiente else '' end,
         case when e.user_id = auth.uid() then e.foto_pedida end
    from public.mc_equipo e
   where e.empresa_id = public.mc_mi_empresa() and e.activo and e.eliminado is null
   order by e.creado
$$;

-- La tabla completa (con correos y celulares) solo la ve el dueño.
-- Cada persona del equipo solo ve su propia fila.
drop policy if exists mc_equipo_ver on public.mc_equipo;
create policy mc_equipo_ver on public.mc_equipo for select to authenticated
  using (empresa_id = (select auth.uid()) or user_id = (select auth.uid()));

do $$
declare f text;
begin
  foreach f in array array['mc_mi_empresa()','mc_mi_miembro()','mc_mi_rol()','mc_mi_perfil(text,text)',
    'mc_mi_foto_cancelar()','mc_equipo_companeros()'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

commit;

-- Comprobación: debe mostrar las 3 columnas nuevas
select column_name from information_schema.columns
 where table_schema = 'public' and table_name = 'mc_equipo' and column_name in ('foto_pendiente', 'foto_pedida', 'eliminado')
 order by column_name;
