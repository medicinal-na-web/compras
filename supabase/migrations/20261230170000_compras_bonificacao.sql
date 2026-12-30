-- BONIFICAR: o comprador registra, por cotação, a quantidade que o fornecedor manda sem cobrar.
-- Custo efetivo = preço × qtd faturada ÷ (qtd faturada + bonificada). O ranking, o escolhido e a
-- justificativa usam o custo efetivo; o total (o que se paga) continua preço × qtd faturada.
alter table public.compras_cotacao add column if not exists bonificacao numeric,
  add column if not exists bonificacao_por text, add column if not exists bonificacao_em timestamptz;

create or replace function public.compras_negociacao_bonificar(p_ciclo integer, p_cdpro integer, p_cnpj text, p_qtd numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if not exists (select 1 from public.compras_ciclo where id = p_ciclo and status in ('aberto', 'travado')) then
    raise exception 'O ciclo % não está em negociação', p_ciclo using errcode = '22023';
  end if;
  if not exists (select 1 from public.compras_cotacao where ciclo_id = p_ciclo and cdpro = p_cdpro and cnpj = p_cnpj and preco is not null) then
    raise exception 'Este fornecedor não cotou o item' using errcode = '22023';
  end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo and itens @> jsonb_build_array(jsonb_build_object('cdpro', p_cdpro))) then
    raise exception 'Este item está num pedido já fechado. Reabra o pedido do fornecedor antes.' using errcode = '22023';
  end if;
  if p_qtd is not null and p_qtd < 0 then raise exception 'Quantidade bonificada inválida' using errcode = '22023'; end if;
  update public.compras_cotacao set bonificacao = nullif(p_qtd, 0), bonificacao_por = a.email, bonificacao_em = now()
   where ciclo_id = p_ciclo and cdpro = p_cdpro and cnpj = p_cnpj;
  return jsonb_build_object('cdpro', p_cdpro, 'cnpj', p_cnpj, 'bonificacao', nullif(p_qtd, 0));
end $$;
revoke all on function public.compras_negociacao_bonificar(integer, integer, text, numeric) from public, anon;
grant execute on function public.compras_negociacao_bonificar(integer, integer, text, numeric) to authenticated;

-- Negociação: preço efetivo nas cotações
do $$
declare d text;
  s1 text := $s$k.preco, k.qtd_min, k.validade, k.lances, k.cego, k.atualizado_em,
             k.preco * greatest(it.quantidade, coalesce(k.qtd_min, 0)) total,$s$;
  s2 text := $s$order by k.preco, k.atualizado_em) end pos$s$;
  s3 text := $s$(select cnpj, fornecedor, preco, total, qtd_min from cot where cot.cdpro = it.cdpro and pos = 1) x) menor,$s$;
  s4 text := $s$(select cot.cnpj, fornecedor, preco, total, qtd_min, pos from cot join esc$s$;
  s5 text := $s$'reduziu', cego, 'total', total,$s$;
  ef text := $s$case when coalesce(k.bonificacao, 0) > 0
                  then k.preco * greatest(it.quantidade, coalesce(k.qtd_min, 0)) / (greatest(it.quantidade, coalesce(k.qtd_min, 0)) + k.bonificacao)
                  else k.preco end$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 or position(s3 in d) = 0 or position(s4 in d) = 0 or position(s5 in d) = 0 then
    raise exception 'trecho não encontrado em compras_negociacao';
  end if;
  d := replace(d, s1, ef || $r$ preco, k.preco preco_fat, k.bonificacao bonif, k.qtd_min, k.validade, k.lances, k.cego, k.atualizado_em,
             k.preco * greatest(it.quantidade, coalesce(k.qtd_min, 0)) total,$r$);
  d := replace(d, s2, 'order by ' || ef || $r$, k.atualizado_em) end pos$r$);
  d := replace(d, s3, $r$(select cnpj, fornecedor, preco, preco_fat, bonif, total, qtd_min from cot where cot.cdpro = it.cdpro and pos = 1) x) menor,$r$);
  d := replace(d, s4, $r$(select cot.cnpj, fornecedor, preco, preco_fat, bonif, total, qtd_min, pos from cot join esc$r$);
  d := replace(d, s5, $r$'reduziu', cego, 'total', total, 'preco_fat', preco_fat, 'bonificacao', bonif,$r$);
  execute d;
end $$;

-- Pedido: grava preço faturado, bonificação e custo efetivo; e-mail mostra os bonificados
do $$
declare d text;
  s1 text := $s$'preco', (i -> 'escolhido' ->> 'preco')::numeric,$s$;
  s2 text := $s$'- %s: %s %s × R$ %s = R$ %s', x ->> 'descr',$s$;
  s3 text := $s$public.compras_num_br((x ->> 'total')::numeric)),$s$;
  s4 text := $s$or (nv.x ->> 'preco')::numeric <> (v.x ->> 'preco')::numeric
    ) s;$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao_fechar_pedido(integer,text,boolean)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 or position(s4 in d) = 0
     or (length(d) - length(replace(d, s3, ''))) / length(s3) <> 1 then
    raise exception 'trecho não encontrado em compras_negociacao_fechar_pedido';
  end if;
  d := replace(d, s1, $r$'preco', coalesce((i -> 'escolhido' ->> 'preco_fat')::numeric, (i -> 'escolhido' ->> 'preco')::numeric),
                                      'bonificacao', (i -> 'escolhido' ->> 'bonif')::numeric, 'preco_efetivo', (i -> 'escolhido' ->> 'preco')::numeric,$r$);
  d := replace(d, s2, $r$'- %s: %s %s × R$ %s = R$ %s%s', x ->> 'descr',$r$);
  d := replace(d, s3, $r$public.compras_num_br((x ->> 'total')::numeric),
                           case when coalesce((x ->> 'bonificacao')::numeric, 0) > 0
                                then format(' + %s %s BONIFICADOS (sem cobrança; custo efetivo R$ %s)', public.compras_num_br((x ->> 'bonificacao')::numeric, null),
                                            coalesce(x ->> 'unida', ''), public.compras_num_br((x ->> 'preco_efetivo')::numeric, null))
                                else '' end),$r$);
  d := replace(d, s4, $r$or (nv.x ->> 'preco')::numeric <> (v.x ->> 'preco')::numeric
          or coalesce((nv.x ->> 'bonificacao')::numeric, 0) <> coalesce((v.x ->> 'bonificacao')::numeric, 0)
    ) s;$r$);
  execute d;
end $$;
