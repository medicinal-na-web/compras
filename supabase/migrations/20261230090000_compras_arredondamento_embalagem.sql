-- 1) Arredondamento por embalagem comercial (sempre para cima, para não faltar no prazo):
--    <10: 1 · <50: 5 · <100: 10 · <500: 50 · <1.000: 100 · <5.000: 250 · <10.000: 500 · <50.000: 1.000 · acima: 5.000
create or replace function public.compras_passo_emb(q numeric)
returns numeric language sql immutable as $$
  select case when q >= 50000 then 5000 when q >= 10000 then 1000 when q >= 5000 then 500 when q >= 1000 then 250
              when q >= 500 then 100 when q >= 100 then 50 when q >= 50 then 10 when q >= 10 then 5 else 1 end;
$$;

do $$
declare d text;
  s text := $s$greatest(round((alvo * c - s) / public.compras_passo(alvo * c - s)) * public.compras_passo(alvo * c - s), 0)$s$;
begin
  d := pg_get_functiondef('public.compras_pedido_fornecedor_prazo(text,integer,integer,numeric,boolean,boolean)'::regprocedure);
  if position(s in d) = 0 then raise exception 'arredondamento não encontrado'; end if;
  d := replace(d, s, $r$greatest(ceil((alvo * c - s) / public.compras_passo_emb(alvo * c - s)) * public.compras_passo_emb(alvo * c - s), 0)$r$);
  execute d;
end $$;

-- 2) Cápsulas: quantidade mínima também vem por milheiro (ex.: 545 = 545.000 cápsulas).
do $$
declare d text; s text := $s$    p_preco := round(p_preco / 1000, 6);
  end if;$s$;
begin
  d := pg_get_functiondef('public.compras_cotar(integer,numeric,numeric,integer,date)'::regprocedure);
  if position(s in d) = 0 then raise exception 'trecho de cápsula não encontrado em compras_cotar'; end if;
  d := replace(d, s, s || $r$
  if p_qtd_min > 0 and p_qtd_min < 1000 and exists (select 1 from public.compras_produto where cdpro = p_cdpro and unida = 'UN' and (descr ilike 'CAPSULA GEL%' or descr ilike 'CAPSULA VEG%' or descr ilike 'CAPSULA%HPMC%')) then
    p_qtd_min := p_qtd_min * 1000;
  end if;$r$);
  execute d;
end $$;

-- corrige as mínimas de cápsula já gravadas por milheiro em ciclos abertos
update public.compras_cotacao k set qtd_min = k.qtd_min * 1000
from public.compras_produto p, public.compras_ciclo c
where p.cdpro = k.cdpro and c.id = k.ciclo_id and c.status in ('aberto', 'travado')
  and k.qtd_min > 0 and k.qtd_min < 1000 and p.unida = 'UN'
  and (p.descr ilike 'CAPSULA GEL%' or p.descr ilike 'CAPSULA VEG%' or p.descr ilike 'CAPSULA%HPMC%' or p.descr ilike 'DRCAPS%');

-- 3) DRCAPS (cápsula HPMC da Capsugel) também é cápsula por milheiro.
do $$
declare d text; f text;
begin
  foreach f in array array['public.compras_cotar(integer,numeric,numeric,integer,date)', 'public.compras_negociacao_preco(integer,integer,text,numeric)'] loop
    d := pg_get_functiondef(f::regprocedure);
    if position($s$descr ilike 'CAPSULA%HPMC%')$s$ in d) = 0 then raise exception 'padrão de cápsula não encontrado em %', f; end if;
    d := replace(d, $s$descr ilike 'CAPSULA%HPMC%')$s$, $s$descr ilike 'CAPSULA%HPMC%' or descr ilike 'DRCAPS%')$s$);
    execute d;
  end loop;
end $$;
