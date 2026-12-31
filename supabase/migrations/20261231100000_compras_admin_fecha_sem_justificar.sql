-- Admin pode fechar o pedido sem justificar as compras acima da referência; o comprador continua obrigado.
-- Os itens pendentes ficam registrados em compras_ciclo_justificativa como fechados pelo administrador.
do $$
declare d text;
  s text := $s$  if pend is not null then
    raise exception 'Justifique a compra antes de fechar o pedido (preço mais de 10%% acima da referência): %', pend using errcode = '22023';
  end if;$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao_fechar_pedido(integer,text,boolean)'::regprocedure);
  if position(s in d) = 0 then raise exception 'trecho da justificativa não encontrado'; end if;
  d := replace(d, s, $r$  if pend is not null and a.papel <> 'admin' then
    raise exception 'Justifique a compra antes de fechar o pedido (preço mais de 10%% acima da referência): %', pend using errcode = '22023';
  elsif pend is not null then
    insert into public.compras_ciclo_justificativa (ciclo_id, cdpro, cnpj, preco, preco_ref, lista, ciente, texto, feito_por)
    select p_ciclo, (i ->> 'cdpro')::int, p_cnpj, (i -> 'escolhido' ->> 'preco')::numeric, (i ->> 'preco_ref')::numeric, (i ->> 'lista')::int,
           false, 'Fechado pelo administrador sem justificativa', a.email
      from jsonb_array_elements(n -> 'itens') i
     where i -> 'escolhido' ->> 'cnpj' = p_cnpj and i ->> 'pedido_fechado' is null and coalesce((i ->> 'justificar')::boolean, false);
  end if;$r$);
  execute d;
end $$;
