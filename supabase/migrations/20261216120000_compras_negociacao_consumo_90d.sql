-- Negociação: consumo de 90 dias e estoque atual (F1 + F2) por item, para avaliar a quantidade mínima
-- e apontar quando o lote vence antes de ser consumido.
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  velho := $v$             coalesce(nullif(p.prcomn, 0), p.prcom) preco_ref
      from public.compras_ciclo_item i$v$;
  if position(velho in d) = 0 then raise exception 'compras_negociacao: it não encontrado'; end if;
  d := replace(d, velho, $v$             coalesce(nullif(p.prcomn, 0), p.prcom) preco_ref,
             l.fisico_90d consumo_90d, coalesce(l.estoque_filial1, 0) + coalesce(l.estoque_filial2, 0) estoque
      from public.compras_ciclo_item i$v$);
  velho := $v$'segundo', segundo, 'cotacoes', cotacoes)$v$;
  if position(velho in d) = 0 then raise exception 'compras_negociacao: json do item não encontrado'; end if;
  d := replace(d, velho, $v$'segundo', segundo, 'cotacoes', cotacoes, 'consumo_90d', consumo_90d, 'estoque', estoque)$v$);
  execute d;
end $$;
