-- Ciclo com redução livre: o fornecedor pode baixar o preço confirmado em qualquer valor
-- (sem o mínimo de 5% por vez). Ligado para o ciclo 6 (GALENA), a pedido do comprador.
alter table public.compras_ciclo add column if not exists reducao_livre boolean not null default false;

do $$
declare d text;
  s text := $s$    elsif p_preco < k.preco and p_preco > round(k.preco * 0.95, 4) then$s$;
begin
  d := pg_get_functiondef('public.compras_cotar(integer,numeric,numeric,integer,date)'::regprocedure);
  if position(s in d) = 0 then raise exception 'regra de 5%% não encontrada'; end if;
  d := replace(d, s, $r$    elsif p_preco < k.preco and p_preco > round(k.preco * 0.95, 4)
          and not coalesce((select x.reducao_livre from public.compras_ciclo x where x.id = k.ciclo_id), false) then$r$);
  execute d;
end $$;

update public.compras_ciclo set reducao_livre = true where id = 6;
