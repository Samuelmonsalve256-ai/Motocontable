-- ════════════════════════════════════════════════════════════════════════════
-- MotoContable · 12_metas.sql  (FASE 15: metas del equipo con premios)
--
-- Solo AGREGA un campo "metas" a la configuración del equipo (mc_config_equipo),
-- para que tu equipo vea las metas y su avance en vivo. No toca ni borra nada.
-- Se puede ejecutar más de una vez sin problema.
-- Requiere haber ejecutado antes 11_equipo.sql.
-- ════════════════════════════════════════════════════════════════════════════

alter table public.mc_config_equipo add column if not exists metas jsonb not null default '[]';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'mc_config_equipo_metas_ok') then
    alter table public.mc_config_equipo add constraint mc_config_equipo_metas_ok
      check (jsonb_typeof(metas) = 'array' and length(metas::text) < 50000);
  end if;
end $$;

-- Comprobación: debe mostrar una fila con "metas"
select column_name, data_type from information_schema.columns
 where table_schema = 'public' and table_name = 'mc_config_equipo' and column_name = 'metas';
