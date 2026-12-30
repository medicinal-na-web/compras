-- Cápsulas: arredonda para o valor MAIS PRÓXIMO em passos grandes
-- (a partir de 100 mil: 100 mil · 10 a 100 mil: 10 mil · abaixo: mil). Ex.: 105.000 → 100.000; 545.000 → 500.000.
-- Demais itens: para cima, por embalagem (compras_passo_emb).
create or replace function public.compras_qtd_arred(p_descr text, p_unida text, q numeric)
returns numeric language sql immutable as $$
  select case
    when q is null or q <= 0 then 0
    when upper(coalesce(p_unida, '')) = 'UN' and (p_descr ilike 'CAPSULA GEL%' or p_descr ilike 'CAPSULA VEG%' or p_descr ilike 'CAPSULA%HPMC%' or p_descr ilike 'DRCAPS%') then
      (select greatest(round(q / s) * s, s) from (select case when q >= 100000 then 100000 when q >= 10000 then 10000 else 1000 end s) x)
    else ceil(q / public.compras_passo_emb(q)) * public.compras_passo_emb(q) end;
$$;

do $$
declare d text;
  s text := $s$greatest(ceil((alvo * c - s) / public.compras_passo_emb(alvo * c - s)) * public.compras_passo_emb(alvo * c - s), 0)$s$;
begin
  d := pg_get_functiondef('public.compras_pedido_fornecedor_prazo(text,integer,integer,numeric,boolean,boolean)'::regprocedure);
  if position(s in d) = 0 then raise exception 'arredondamento não encontrado'; end if;
  d := replace(d, s, $r$public.compras_qtd_arred(descr, unida, alvo * c - s)$r$);
  execute d;
end $$;
