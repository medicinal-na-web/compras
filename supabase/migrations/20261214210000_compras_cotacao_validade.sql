-- Validade do lote: obrigatória quando a quantidade mínima do fornecedor passa da quantidade pedida.
alter table public.compras_cotacao add column if not exists validade date;
alter table public.compras_cotacao_hist add column if not exists validade date;

drop function if exists public.compras_cotar(integer, numeric, numeric, integer);
create or replace function public.compras_cotar(p_cdpro integer, p_preco numeric default null, p_qtd_min numeric default null,
                                                p_ciclo integer default null, p_validade date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare a public.compras_acesso; c public.compras_ciclo; k public.compras_cotacao; q numeric;
begin
  a := public.compras_exige(array['fornecedor']);
  select cc.* into c from public.compras_ciclo cc
  where cc.status = 'aberto' and (p_ciclo is null or cc.id = p_ciclo)
    and (cc.so_cnpj is null or a.cdfnr = any (cc.so_cnpj))
    and exists (select 1 from public.compras_ciclo_item i where i.ciclo_id = cc.id and i.cdpro = p_cdpro and i.retirado_em is null)
  order by cc.id desc limit 1;
  if c.id is null then raise exception 'Este item não está em uma cotação aberta' using errcode = '22023'; end if;
  if c.fecha_em is not null and c.fecha_em <= now() then
    raise exception 'A cotação fechou em %. Não é mais possível alterar.', to_char(c.fecha_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI')
      using errcode = '22023';
  end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = c.id and cnpj = a.cdfnr) then
    raise exception 'Seu pedido deste ciclo já foi fechado pela Medicinal. Não é mais possível alterar.' using errcode = '22023';
  end if;
  if p_preco is not null and p_preco <= 0 then raise exception 'Informe um preço maior que zero' using errcode = '22023'; end if;
  if p_validade is not null and p_validade <= current_date then
    raise exception 'A validade do lote precisa ser uma data futura' using errcode = '22023';
  end if;
  insert into public.compras_cotacao (ciclo_id, cdpro, cnpj, atualizado_por)
  values (c.id, p_cdpro, a.cdfnr, a.email) on conflict do nothing;
  select * into k from public.compras_cotacao where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr for update;
  if p_preco is not null then
    if k.preco is null then
      update public.compras_cotacao set preco = p_preco, lances = 1 where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr;
    elsif p_preco < k.preco then
      update public.compras_cotacao set preco = p_preco, lances = lances + 1, cego = true
      where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr;
    elsif p_preco > k.preco then
      raise exception 'Só é possível reduzir: seu preço atual é R$ %', replace(to_char(k.preco, 'FM999999990.00'), '.', ',') using errcode = '22023';
    end if;
  end if;
  if p_qtd_min is not null then
    update public.compras_cotacao set qtd_min = nullif(p_qtd_min, 0) where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr;
  end if;
  if p_validade is not null then
    update public.compras_cotacao set validade = p_validade where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr;
  end if;
  update public.compras_cotacao set atualizado_em = now(), atualizado_por = a.email
  where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr returning * into k;
  insert into public.compras_cotacao_hist (ciclo_id, cdpro, cnpj, preco, qtd_min, validade, feito_por)
  values (c.id, p_cdpro, a.cdfnr, k.preco, k.qtd_min, k.validade, a.email);
  select quantidade into q from public.compras_ciclo_qtd(c.id) where cdpro = p_cdpro;
  return jsonb_build_object('ciclo', c.id, 'preco', k.preco, 'qtd_min', k.qtd_min, 'validade', k.validade, 'lances', k.lances, 'cego', k.cego,
                            'falta_validade', k.qtd_min > coalesce(q, 0) and k.validade is null);
end $function$;
revoke all on function public.compras_cotar(integer, numeric, numeric, integer, date) from public, anon;
grant execute on function public.compras_cotar(integer, numeric, numeric, integer, date) to authenticated;

-- a tela do fornecedor e a Negociação passam a receber a validade
do $$
declare d text := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
begin
  d := replace(d, $x$'preco', k.preco, 'qtd_min', k.qtd_min,$x$, $x$'preco', k.preco, 'qtd_min', k.qtd_min, 'validade', k.validade,$x$);
  if d not like $x$%'validade', k.validade%$x$ then raise exception 'cotacao_listar: trecho não encontrado'; end if;
  execute d;
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  d := replace(d, $x$k.preco, k.qtd_min, k.lances, k.cego, k.atualizado_em,$x$, $x$k.preco, k.qtd_min, k.validade, k.lances, k.cego, k.atualizado_em,$x$);
  d := replace(d, $x$'preco', preco, 'qtd_min', qtd_min, 'lances', lances,$x$, $x$'preco', preco, 'qtd_min', qtd_min, 'validade', validade, 'lances', lances,$x$);
  if d not like $x$%k.validade, k.lances%$x$ or d not like $x$%'validade', validade%$x$ then raise exception 'negociacao: trecho não encontrado'; end if;
  execute d;
end $$;

-- e-mail pedindo a validade do lote dos itens com mínima acima do pedido e sem validade
alter table public.compras_email drop constraint compras_email_tipo_check;
alter table public.compras_email add constraint compras_email_tipo_check
  check (tipo = any (array['convite', 'inclusao', 'retirada', 'interesse', 'pedido', 'validade']));

create or replace function public.compras_pedir_validade(p_ciclo integer)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare a public.compras_acesso; r record; para text[]; nome text; prazo text; n integer := 0; m integer := 0;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  select to_char(fecha_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY "às" HH24:MI') into prazo
  from public.compras_ciclo where id = p_ciclo and status = 'aberto' and fecha_em > now();
  if prazo is null then raise exception 'O ciclo % não está aberto para cotação', p_ciclo using errcode = '22023'; end if;
  for r in
    select k.cnpj, array_agg(k.cdpro order by k.cdpro) itens,
           string_agg(format('- %s (%s): sua quantidade mínima é %s %s; nossa necessidade é %s %s',
                             btrim(regexp_replace(d.descr, '\*', '', 'g')), k.cdpro,
                             public.compras_num_br(k.qtd_min, 0), coalesce(d.unida, ''), public.compras_num_br(q.quantidade, 0), coalesce(d.unida, '')),
                      E'\n' order by btrim(regexp_replace(d.descr, '\*', '', 'g'))) lista
    from public.compras_cotacao k
    join public.compras_ciclo_qtd(p_ciclo) q on q.cdpro = k.cdpro
    cross join lateral public.compras_item_descr(k.cdpro, p_ciclo) d
    where k.ciclo_id = p_ciclo and k.qtd_min > q.quantidade and k.validade is null
    group by k.cnpj
  loop
    select coalesce(array_agg(email order by email), '{}') into para
    from public.compras_acesso where papel = 'fornecedor' and ativo and cdfnr = r.cnpj;
    nome := public.compras_nome_fornecedor(r.cnpj);
    insert into public.compras_email (ciclo_id, tipo, cnpj, para, assunto, corpo, itens, status)
    values (p_ciclo, 'validade', r.cnpj, para,
      format('Ciclo %s: informe a validade do lote (%s %s)', p_ciclo, cardinality(r.itens), case when cardinality(r.itens) = 1 then 'item' else 'itens' end),
      case when nome is not null then format(E'Olá, %s.\n\n', nome) else E'Olá.\n\n' end
      || format(E'Obrigado pela sua cotação no ciclo %s. Nos itens abaixo a quantidade mínima que você informou é maior que a nossa necessidade. Para avaliarmos a compra da quantidade mínima, precisamos da validade do lote:\n\n', p_ciclo)
      || r.lista
      || E'\n\nNo Portal de Compras, informe a validade no campo "Validade do lote" de cada um desses itens.'
      || format(E'\nPrazo: até %s (horário de Brasília).\n', prazo)
      || E'\nhttps://portalcompras.medicinalnaweb.com.br\n\nEquipe de Compras · Medicinal',
      r.itens, case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end);
    n := n + 1; m := m + cardinality(r.itens);
  end loop;
  return jsonb_build_object('fornecedores', n, 'itens', m);
end $function$;
revoke all on function public.compras_pedir_validade(integer) from public, anon;
grant execute on function public.compras_pedir_validade(integer) to authenticated;
