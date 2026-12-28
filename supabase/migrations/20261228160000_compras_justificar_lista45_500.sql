-- Listas 4 e 5: só exigem justificativa (preço > 10% acima da referência) quando o item passa de R$ 500.
do $$
declare d text;
  s text := $s$'justificar', coalesce(preco_ref > 0 and (escolhido ->> 'preco')::numeric > preco_ref * 1.10$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  if position(s in d) = 0 then raise exception 'trecho não encontrado em compras_negociacao'; end if;
  d := replace(d, s, s || $r$
                                 and (coalesce(lista, 0) not in (4, 5) or coalesce((escolhido ->> 'total')::numeric, 0) > 500)$r$);
  execute d;
end $$;
