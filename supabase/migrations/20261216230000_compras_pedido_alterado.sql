-- Fechar pedido de novo (após reabrir): o e-mail sai como PEDIDO ALTERADO, dizendo que substitui
-- o pedido anterior e listando o que mudou (incluídos, retirados, alterados). Cópia ao comprador igual.
create or replace function public.compras_negociacao_fechar_pedido(p_ciclo integer, p_cnpj text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo; n jsonb; its jsonb; tot numeric; para text[]; nome text;
        corpo text; assunto text; eid bigint; lista text; pend text;
        ant public.compras_ciclo_pedido_hist; mud text; quando text; aviso text;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  select * into c from public.compras_ciclo where id = p_ciclo;
  if c.id is null or c.status = 'montagem' then raise exception 'Ciclo % não foi lançado', p_ciclo using errcode = '22023'; end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo and cnpj = p_cnpj) then
    raise exception 'O pedido desse fornecedor já foi fechado' using errcode = '22023';
  end if;
  n := public.compras_negociacao(p_ciclo);
  select jsonb_agg(jsonb_build_object('cdpro', (i ->> 'cdpro')::int, 'descr', i ->> 'descr', 'unida', i ->> 'unida',
                                      'quantidade', (i ->> 'quantidade')::numeric, 'preco', (i -> 'escolhido' ->> 'preco')::numeric,
                                      'qtd_min', (i -> 'escolhido' ->> 'qtd_min')::numeric, 'total', (i -> 'escolhido' ->> 'total')::numeric)
                   order by i ->> 'descr'),
         sum((i -> 'escolhido' ->> 'total')::numeric)
    into its, tot
  from jsonb_array_elements(n -> 'itens') i
  where i -> 'escolhido' ->> 'cnpj' = p_cnpj and i ->> 'pedido_fechado' is null;
  if its is null then raise exception 'Esse fornecedor não ganhou nenhum item neste ciclo' using errcode = '22023'; end if;

  select string_agg(i ->> 'descr', ', ' order by i ->> 'descr') into pend
  from jsonb_array_elements(n -> 'itens') i
  where i -> 'escolhido' ->> 'cnpj' = p_cnpj and i ->> 'pedido_fechado' is null and coalesce((i ->> 'justificar')::boolean, false);
  if pend is not null then
    raise exception 'Justifique a compra antes de fechar o pedido (preço mais de 10%% acima da referência): %', pend using errcode = '22023';
  end if;

  insert into public.compras_ciclo_escolha (ciclo_id, cdpro, cnpj, escolhido_por)
  select p_ciclo, (x ->> 'cdpro')::int, p_cnpj, a.email from jsonb_array_elements(its) x
  on conflict (ciclo_id, cdpro) do update set cnpj = excluded.cnpj, escolhido_por = excluded.escolhido_por, escolhido_em = now();

  select coalesce(array_agg(email order by email), '{}') into para
  from public.compras_acesso where papel = 'fornecedor' and ativo and cdfnr = p_cnpj;
  nome := coalesce((select coalesce(fantasia, razao) from public.compras_fornecedor where cnpj = p_cnpj), public.compras_nome_fornecedor(p_cnpj), 'fornecedor');
  select string_agg(format('- %s: %s %s × R$ %s = R$ %s', x ->> 'descr',
                           public.compras_num_br((x ->> 'quantidade')::numeric, null), coalesce(x ->> 'unida', ''),
                           public.compras_num_br((x ->> 'preco')::numeric, case when (x ->> 'preco')::numeric = round((x ->> 'preco')::numeric, 2) then 2 end), public.compras_num_br((x ->> 'total')::numeric)),
                    E'\n' order by x ->> 'descr')
    into lista from jsonb_array_elements(its) x;

  -- pedido anterior (fechado e depois reaberto)?
  select * into ant from public.compras_ciclo_pedido_hist
   where ciclo_id = p_ciclo and cnpj = p_cnpj and acao = 'fechado' order by feito_em desc limit 1;
  if ant.ciclo_id is not null then
    quando := to_char(ant.feito_em at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24:MI');
    with novo as (select (x ->> 'cdpro')::int cd, x from jsonb_array_elements(its) x),
         velho as (select (x ->> 'cdpro')::int cd, x from jsonb_array_elements(ant.itens) x)
    select string_agg(l, E'\n' order by o, d) into mud from (
      select 1 o, nv.x ->> 'descr' d, format('+ Incluído: %s: %s %s × R$ %s', nv.x ->> 'descr', public.compras_num_br((nv.x ->> 'quantidade')::numeric, null), coalesce(nv.x ->> 'unida', ''), public.compras_num_br((nv.x ->> 'preco')::numeric, null)) l
        from novo nv where not exists (select 1 from velho v where v.cd = nv.cd)
      union all
      select 2, v.x ->> 'descr', format('- Retirado: %s (era %s %s × R$ %s)', v.x ->> 'descr', public.compras_num_br((v.x ->> 'quantidade')::numeric, null), coalesce(v.x ->> 'unida', ''), public.compras_num_br((v.x ->> 'preco')::numeric, null))
        from velho v where not exists (select 1 from novo nv where nv.cd = v.cd)
      union all
      select 3, nv.x ->> 'descr', format('~ Alterado: %s:%s%s', nv.x ->> 'descr',
               case when (nv.x ->> 'quantidade')::numeric <> (v.x ->> 'quantidade')::numeric
                    then format(' quantidade %s → %s %s', public.compras_num_br((v.x ->> 'quantidade')::numeric, null), public.compras_num_br((nv.x ->> 'quantidade')::numeric, null), coalesce(nv.x ->> 'unida', '')) else '' end,
               case when (nv.x ->> 'preco')::numeric <> (v.x ->> 'preco')::numeric
                    then format(' preço R$ %s → R$ %s', public.compras_num_br((v.x ->> 'preco')::numeric, null), public.compras_num_br((nv.x ->> 'preco')::numeric, null)) else '' end)
        from novo nv join velho v on v.cd = nv.cd
       where (nv.x ->> 'quantidade')::numeric <> (v.x ->> 'quantidade')::numeric or (nv.x ->> 'preco')::numeric <> (v.x ->> 'preco')::numeric
    ) s;
    mud := coalesce(mud, 'Nenhum item mudou em relação ao pedido anterior.');
    aviso := format(E'ATENÇÃO: este e-mail SUBSTITUI o pedido enviado em %s. Considere apenas o pedido abaixo (não some os dois).\n\nO que mudou:\n%s\n\n', quando, mud);
    assunto := format('Medicinal: PEDIDO ALTERADO · ciclo %s (substitui o pedido de %s)', p_ciclo, quando);
    corpo := format(E'Olá, %s.\n\nAlteramos o seu pedido do ciclo %s de compras da Medicinal.\n\n%sPedido completo (%s %s):\n\n%s\n\nTotal do pedido: R$ %s (antes: R$ %s)\n\n'
                    || E'Os preços e quantidades acima são os da sua cotação no portal. Em breve enviaremos o pedido formal.\n'
                    || E'Portal de Compras: https://portalcompras.medicinalnaweb.com.br\n\nEquipe de Compras · Medicinal',
                    nome, p_ciclo, aviso, jsonb_array_length(its), case when jsonb_array_length(its) = 1 then 'item' else 'itens' end,
                    lista, public.compras_num_br(tot), public.compras_num_br(ant.total));
  else
    aviso := '';
    assunto := format('Medicinal: pedido fechado · ciclo %s', p_ciclo);
    corpo := format(E'Olá, %s.\n\nFechamos o seu pedido do ciclo %s de compras da Medicinal. Você ganhou %s %s:\n\n%s\n\nTotal do pedido: R$ %s\n\n'
                    || E'Os preços e quantidades acima são os da sua cotação no portal. Em breve enviaremos o pedido formal.\n'
                    || E'Portal de Compras: https://portalcompras.medicinalnaweb.com.br\n\nEquipe de Compras · Medicinal',
                    nome, p_ciclo, jsonb_array_length(its), case when jsonb_array_length(its) = 1 then 'item' else 'itens' end,
                    lista, public.compras_num_br(tot));
  end if;
  insert into public.compras_email (ciclo_id, tipo, cnpj, para, assunto, corpo, itens, status)
  values (p_ciclo, 'pedido', p_cnpj, para, assunto, corpo,
          (select array_agg((x ->> 'cdpro')::int) from jsonb_array_elements(its) x),
          case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end)
  returning id into eid;

  insert into public.compras_email (ciclo_id, tipo, cnpj, para, assunto, corpo, itens, status)
  values (p_ciclo, 'pedido_copia', p_cnpj, array[a.email],
          format('Cópia: %s · %s · ciclo %s', case when ant.ciclo_id is null then 'pedido fechado' else 'PEDIDO ALTERADO' end, nome, p_ciclo),
          format(E'Cópia do %s (portal de compras).\n\nFornecedor: %s (CNPJ %s)\nCiclo: %s\nFechado por: %s em %s\nE-mail ao fornecedor: %s\n\n%s%s %s:\n\n%s\n\nTotal do pedido: R$ %s%s\n\nPortal de Compras: https://portalcompras.medicinalnaweb.com.br',
                 case when ant.ciclo_id is null then 'fechamento de pedido' else 'fechamento de pedido ALTERADO' end,
                 nome, p_cnpj, p_ciclo, a.email, to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'),
                 case when cardinality(para) = 0 then 'fornecedor SEM e-mail cadastrado no portal: avise por outro meio' else array_to_string(para, ', ') end,
                 aviso, jsonb_array_length(its), case when jsonb_array_length(its) = 1 then 'item' else 'itens' end, lista, public.compras_num_br(tot),
                 case when ant.ciclo_id is null then '' else ' (antes: R$ ' || public.compras_num_br(ant.total) || ')' end),
          (select array_agg((x ->> 'cdpro')::int) from jsonb_array_elements(its) x), 'pendente');

  insert into public.compras_ciclo_pedido (ciclo_id, cnpj, fechado_por, itens, total, email_id)
  values (p_ciclo, p_cnpj, a.email, its, tot, eid);
  insert into public.compras_ciclo_pedido_hist (ciclo_id, cnpj, acao, itens, total, feito_por)
  values (p_ciclo, p_cnpj, 'fechado', its, tot, a.email);
  return jsonb_build_object('itens', jsonb_array_length(its), 'total', tot, 'email', case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end,
                            'para', para, 'copia', a.email, 'alterado', ant.ciclo_id is not null);
end $$;
