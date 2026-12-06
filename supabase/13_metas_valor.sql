-- ════════════════════════════════════════════════════════════════════════════
-- MotoContable · 13_metas_valor.sql  (FASE 16: metas por dinero vendido)
--
-- Solo AGREGA el campo "valor" (precio de la venta o de la compra) a las
-- comisiones del equipo, para poder poner metas como "el que venda 100
-- millones gana un bono". Llena el valor de las comisiones que ya existen con
-- el precio de su solicitud aprobada. No borra nada y se puede ejecutar más
-- de una vez. Requiere haber ejecutado antes 11_equipo.sql.
-- ════════════════════════════════════════════════════════════════════════════

alter table public.mc_comisiones add column if not exists valor numeric not null default 0;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'mc_comisiones_valor_ok') then
    alter table public.mc_comisiones add constraint mc_comisiones_valor_ok check (valor >= 0);
  end if;
end $$;

-- Las comisiones que ya existen toman el precio de su solicitud (solo si aún no tienen valor)
update public.mc_comisiones c
   set valor = greatest(0, (s.datos->>'precio')::numeric)
  from public.mc_solicitudes s
 where c.solicitud_id = s.id and c.valor = 0
   and (s.datos->>'precio') ~ '^[0-9]+(\.[0-9]+)?$';

-- Comprobación: debe mostrar una fila con "valor"
select column_name, data_type from information_schema.columns
 where table_schema = 'public' and table_name = 'mc_comisiones' and column_name = 'valor';
