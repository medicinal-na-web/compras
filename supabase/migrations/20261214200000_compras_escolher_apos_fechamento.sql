-- Negociação: o comprador pode trocar o fornecedor escolhido também depois do prazo (ciclo travado).
-- Continua bloqueado: ciclo em montagem ou inativo, e item de pedido já fechado (reabrir o pedido para trocar).
do $$
declare d text := pg_get_functiondef('public.compras_negociacao_escolher(integer,integer,text)'::regprocedure);
begin
  d := replace(d,
    $x$if exists (select 1 from public.compras_ciclo where id = p_ciclo and status = 'travado') then
    raise exception 'O ciclo % já foi fechado', p_ciclo using errcode = '22023';$x$,
    $x$if not exists (select 1 from public.compras_ciclo where id = p_ciclo and status in ('aberto', 'travado')) then
    raise exception 'O ciclo % não está em negociação', p_ciclo using errcode = '22023';$x$);
  if d not like '%não está em negociação%' then raise exception 'trecho esperado não encontrado'; end if;
  execute d;
end $$;
