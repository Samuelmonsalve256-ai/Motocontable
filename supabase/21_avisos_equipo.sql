-- ════════════════════════════════════════════════════════════════════════════
-- MotoContable · 21_avisos_equipo.sql  (FASE 26: ver quién de tu equipo tiene los avisos activados)
--
-- Solo AGREGA una función de lectura. No borra ni cambia ninguno de tus datos.
-- Se puede ejecutar más de una vez sin problema. Requiere 11, 14 y 15.
--
-- Le dice al dueño, por cada persona de su equipo, en cuántos celulares tiene
-- los avisos activados y cuándo los activó. Nada más: ni las llaves ni las
-- direcciones de los celulares salen de la nube.
-- ════════════════════════════════════════════════════════════════════════════

create or replace function public.mc_equipo_avisos()
returns table (miembro_id uuid, celulares int, dispositivos text, ultimo timestamptz)
language sql stable security definer set search_path = public as $$
  select m.id, count(s.id)::int, coalesce(string_agg(distinct nullif(split_part(s.dispositivo, ' ', 1), ''), ', '), ''), max(s.actualizado)
    from public.mc_equipo m
    left join public.mc_push_suscripciones s on s.user_id = m.user_id
   where m.empresa_id = (select auth.uid()) and m.user_id is not null and m.eliminado is null
   group by m.id
$$;

revoke execute on function public.mc_equipo_avisos() from public, anon;
grant execute on function public.mc_equipo_avisos() to authenticated;

-- Comprobación: debe mostrar una fila con "mc_equipo_avisos"
select proname from pg_proc where proname = 'mc_equipo_avisos';
