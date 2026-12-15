-- Preço confirmado: cada redução precisa ser de pelo menos 5% sobre o preço atual.
-- Com isso o fornecedor volta a ver se ganha ou perde depois de reduzir (fim do "lance às cegas").
-- A coluna cego continua sendo gravada (significa "já reduziu", usada na Negociação).

do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_cotar(integer,numeric,numeric,integer,date)'::regprocedure);
  velho := $v$    elsif p_preco < k.preco then
      update public.compras_cotacao set preco = p_preco, lances = lances + 1, cego = true$v$;
  if position(velho in d) = 0 then raise exception 'compras_cotar: trecho da redução não encontrado'; end if;
  d := replace(d, velho, $v$    elsif p_preco < k.preco and p_preco > round(k.preco * 0.95, 4) then
      raise exception 'A redução mínima é de 5%%: informe até R$ % (seu preço atual é R$ %)',
        replace(to_char(round(k.preco * 0.95, 4), 'FM999999990.0099'), '.', ','),
        replace(to_char(k.preco, 'FM999999990.0099'), '.', ',') using errcode = '22023';
    elsif p_preco < k.preco then
      update public.compras_cotacao set preco = p_preco, lances = lances + 1, cego = true$v$);
  execute d;
end $$;

do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  velho := $v$ then 'rascunho' when k.cego then 'cego'$v$;
  if position(velho in d) = 0 then raise exception 'compras_cotacao_listar: status cego não encontrado'; end if;
  d := replace(d, velho, $v$ then 'rascunho'$v$);
  execute d;
end $$;
