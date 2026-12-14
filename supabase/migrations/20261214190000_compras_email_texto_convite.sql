-- E-mails aos fornecedores: nome limpo na saudação, número de itens da cotação no convite
-- e aviso de que dá para cotar qualquer item do ciclo (opção "Todos os itens da cotação").
create or replace function public.compras_nome_fornecedor(p_cnpj text)
returns text language sql stable security definer set search_path to 'public' as $function$
  select nullif(btrim(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(
           case when f.fantasia is null or f.fantasia ~ '\.\.\s*$' then coalesce(f.razao, f.fantasia) else f.fantasia end,
           '\*', '', 'g'),                                   -- marcadores internos
           '\(\s*(novo|antigo)\s*\)', '', 'gi'),             -- (NOVO), (ANTIGO)
           '\s+(ltda|eireli|me|epp|s/?a)\.?(\s*-\s*(me|epp))?\s*$', '', 'i'),  -- sufixo societário
           '\s+\)', ')', 'g'),
           '\(\)', '', 'g'),
           '[\s.]+$', '')), '')
  from public.compras_fornecedor f where f.cnpj = p_cnpj;
$function$;
revoke all on function public.compras_nome_fornecedor(text) from public, anon, authenticated;

create or replace function public.compras_enfileirar(p_ciclo integer, p_tipo text, p_cnpj text, p_itens integer[])
returns void language plpgsql security definer set search_path to 'public' as $function$
declare para text[]; nome text; lista text; n integer := coalesce(array_length(p_itens, 1), 0); total integer;
        assunto text; corpo text; prazo text;
begin
  select coalesce(array_agg(email order by email), '{}') into para
  from public.compras_acesso where papel = 'fornecedor' and ativo and cdfnr = p_cnpj;
  nome := public.compras_nome_fornecedor(p_cnpj);
  select to_char(fecha_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY "às" HH24:MI') into prazo from public.compras_ciclo where id = p_ciclo;
  select count(*) into total from public.compras_ciclo_item where ciclo_id = p_ciclo and retirado_em is null;
  select string_agg('- ' || btrim(regexp_replace(d.descr, '\*', '', 'g')) || case when i > 0 then ' (' || i || ')' else '' end, E'\n' order by btrim(regexp_replace(d.descr, '\*', '', 'g'))) into lista
  from unnest(p_itens) i cross join lateral public.compras_item_descr(i, p_ciclo) d;
  assunto := case p_tipo
    when 'convite'  then format('Medicinal: cotação do ciclo %s aberta (%s itens)', p_ciclo, total)
                         || case when prazo is not null then ' até ' || prazo else '' end
    when 'inclusao' then format('Ciclo %s: %s à cotação da Medicinal', p_ciclo, case when n = 1 then 'item adicionado' else n || ' itens adicionados' end)
    else                 format('Ciclo %s: %s da cotação da Medicinal', p_ciclo, case when n = 1 then 'item retirado' else n || ' itens retirados' end) end;
  corpo := case when nome is not null then format(E'Olá, %s.\n\n', nome) else E'Olá.\n\n' end
    || case p_tipo
         when 'convite'  then format(E'A cotação do ciclo %s de compras da Medicinal está aberta, com %s %s.\n', p_ciclo, total, case when total = 1 then 'item' else 'itens' end)
         when 'inclusao' then format(E'Incluímos na cotação do ciclo %s:\n', p_ciclo)
         else                 format(E'Retiramos da cotação do ciclo %s (não precisa mais cotar):\n', p_ciclo) end
    || case when lista is not null
            then case when p_tipo = 'convite' then format(E'\nItens que você costuma fornecer (%s):\n', n) else '' end || lista || E'\n'
            else '' end
    || case when p_tipo = 'convite'
            then format(E'\nNo portal você também pode cotar qualquer outro item do ciclo: escolha "Todos os itens da cotação" para ver os %s itens.\n', total)
            else '' end
    || case when prazo is not null and p_tipo <> 'retirada'
            then format(E'\nPrazo: até %s (horário de Brasília). Depois disso a cotação fecha e não aceita mais preços nem alterações.\n', prazo) else '' end
    || E'\nAcesse o Portal de Compras para informar ou rever seus preços:\nhttps://portalcompras.medicinalnaweb.com.br\n\nEquipe de Compras · Medicinal';
  insert into public.compras_email (ciclo_id, tipo, cnpj, para, assunto, corpo, itens, status)
  values (p_ciclo, p_tipo, p_cnpj, para, assunto, corpo, coalesce(p_itens, '{}'),
          case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end);
end $function$;
