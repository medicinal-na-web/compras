-- Painel de bonificação do fornecedor: preço de referência por item (para mostrar a diferença a cobrir)
-- e valor de referência de cada produto bonificado (amortização).
do $$
declare d text; s text := $s$'bonificacao', k.bonificacao,$s$;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  if position(s in d) = 0 then raise exception 'trecho não encontrado em compras_cotacao_listar'; end if;
  d := replace(d, s, $r$'bonificacao', k.bonificacao,
        'preco_ref', (select coalesce(nullif(x.prcomn, 0), x.prcom) from public.compras_produto x where x.cdpro = i.cdpro),$r$);
  execute d;
end $$;

do $$
declare d text;
  s1 text := $s$'quantidade', b.quantidade, 'criado_em', b.criado_em) order by b.ciclo_id, b.id)
      from public.compras_ciclo_bonif_extra b join public.compras_ciclo c on c.id = b.ciclo_id$s$;
begin
  d := pg_get_functiondef('public.compras_bonif_extra_listar(integer)'::regprocedure);
  if position(s1 in d) = 0 then raise exception 'trecho não encontrado em compras_bonif_extra_listar'; end if;
  d := replace(d, s1, $r$'quantidade', b.quantidade, 'criado_em', b.criado_em,
                                                         'valor_ref', b.quantidade * coalesce(nullif(p.prcomn, 0), p.prcom)) order by b.ciclo_id, b.id)
      from public.compras_ciclo_bonif_extra b join public.compras_ciclo c on c.id = b.ciclo_id
      left join public.compras_produto p on p.cdpro = b.cdpro$r$);
  execute d;
end $$;
