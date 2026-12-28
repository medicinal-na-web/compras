-- Fechar pedido: quantidade ou valor fora do normal exige confirmação (p_confirmar = true).
-- Fora do normal: quantidade > 10x o consumo de 90 dias; item acima de R$ 50.000;
-- pedido fechado de novo com total acima de 3x o anterior. A confirmação fica no histórico (alerta).
alter table public.compras_ciclo_pedido_hist add column if not exists alerta text;

do $$
declare d text;
  s0 text := 'compras_negociacao_fechar_pedido(p_ciclo integer, p_cnpj text)';
  s1 text := 'igual boolean := false;';
  s2 text := $x$    raise exception 'Justifique a compra antes de fechar o pedido (preço mais de 10%% acima da referência): %', pend using errcode = '22023';
  end if;$x$;
  s3 text := $x$  insert into public.compras_ciclo_pedido_hist (ciclo_id, cnpj, acao, itens, total, feito_por)
  values (p_ciclo, p_cnpj, 'fechado', its, tot, a.email);$x$;
begin
  d := pg_get_functiondef('public.compras_negociacao_fechar_pedido(integer,text)'::regprocedure);
  if position(s0 in d) = 0 or position(s1 in d) = 0 or position(s2 in d) = 0 or position(s3 in d) = 0 then
    raise exception 'trecho não encontrado em compras_negociacao_fechar_pedido';
  end if;
  d := replace(d, s0, 'compras_negociacao_fechar_pedido(p_ciclo integer, p_cnpj text, p_confirmar boolean DEFAULT false)');
  d := replace(d, s1, s1 || ' fora text; tot_ant numeric;');
  d := replace(d, s2, s2 || $r$

  select string_agg(format('%s: %s %s (consumo 90 dias: %s; total R$ %s)', i ->> 'descr',
                           public.compras_num_br((i ->> 'quantidade')::numeric, null), coalesce(i ->> 'unida', ''),
                           coalesce(public.compras_num_br((i ->> 'consumo_90d')::numeric, null), 'sem consumo'),
                           public.compras_num_br((i -> 'escolhido' ->> 'total')::numeric)), '; ' order by i ->> 'descr')
    into fora
  from jsonb_array_elements(n -> 'itens') i
  where i -> 'escolhido' ->> 'cnpj' = p_cnpj and i ->> 'pedido_fechado' is null
    and ((coalesce((i ->> 'consumo_90d')::numeric, 0) > 0 and (i ->> 'quantidade')::numeric > 10 * (i ->> 'consumo_90d')::numeric)
         or (i -> 'escolhido' ->> 'total')::numeric > 50000);
  select h.total into tot_ant from public.compras_ciclo_pedido_hist h
   where h.ciclo_id = p_ciclo and h.cnpj = p_cnpj and h.acao = 'fechado' order by h.feito_em desc limit 1;
  if tot_ant > 0 and tot > 3 * tot_ant then
    fora := concat_ws('; ', fora, format('total do pedido R$ %s, mais de 3x o anterior (R$ %s)', public.compras_num_br(tot), public.compras_num_br(tot_ant)));
  end if;
  if fora is not null and not coalesce(p_confirmar, false) then
    raise exception 'Quantidade ou valor fora do normal: confira antes de fechar. %', fora using errcode = '22023', hint = 'confirmar';
  end if;$r$);
  d := replace(d, s3, $r$  insert into public.compras_ciclo_pedido_hist (ciclo_id, cnpj, acao, itens, total, feito_por, alerta)
  values (p_ciclo, p_cnpj, 'fechado', its, tot, a.email, case when fora is not null then 'Confirmado fora do normal: ' || fora end);$r$);
  execute d;
end $$;
drop function public.compras_negociacao_fechar_pedido(integer, text);
revoke all on function public.compras_negociacao_fechar_pedido(integer, text, boolean) from public, anon;
grant execute on function public.compras_negociacao_fechar_pedido(integer, text, boolean) to authenticated;
