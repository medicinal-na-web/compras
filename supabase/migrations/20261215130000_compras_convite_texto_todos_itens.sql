-- Tela do fornecedor abre com todos os itens; o filtro "Só os itens que você costuma fornecer" é opcional.
-- Ajusta a frase do convite.
do $$
declare d text; velho text := 'No portal você também pode cotar qualquer outro item do ciclo: escolha "Todos os itens da cotação" para ver os %s itens.';
begin
  d := pg_get_functiondef('public.compras_enfileirar(integer,text,text,integer[])'::regprocedure);
  if position(velho in d) = 0 then raise exception 'frase do convite não encontrada'; end if;
  d := replace(d, velho, 'No portal aparecem todos os %s itens do ciclo e você pode cotar qualquer um. Para ver só os seus, marque "Só os itens que você costuma fornecer".');
  execute d;
end $$;
