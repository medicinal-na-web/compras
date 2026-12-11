-- Ciclo de teste com mais de um fornecedor: so_cnpj vira lista de CNPJs.
-- Segundo fornecedor de teste (alias +fornecedor2 do Gmail, entrega na mesma caixa).
alter table public.compras_ciclo alter column so_cnpj type text[] using case when so_cnpj is null then null else array[so_cnpj] end;
comment on column public.compras_ciclo.so_cnpj is 'Ciclo de teste: se preenchido, só os fornecedores com estes CNPJs veem e cotam. Nulo = ciclo normal.';

create or replace function public.compras_cotacao_listar(p_todos boolean default false)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare a public.compras_acesso; r jsonb;
begin
  a := public.compras_exige(array['fornecedor']);
  with ab as (select * from public.compras_ciclo where status = 'aberto' and (so_cnpj is null or a.cdfnr = any (so_cnpj)))
  select jsonb_build_object(
    'ciclos', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'fecha_em', fecha_em, 'fechada', fecha_em <= now()) order by fecha_em, id) from ab), '[]'::jsonb),
    'ciclo', (select min(id) from ab),
    'fecha_em', (select min(fecha_em) from ab where fecha_em > now()),
    'fechada', not exists (select 1 from ab where fecha_em > now()) and exists (select 1 from ab),
    'itens', coalesce((
      select jsonb_agg(jsonb_build_object(
        'ciclo', c.id, 'fecha_em', c.fecha_em, 'fechada', c.fecha_em <= now(),
        'cdpro', i.cdpro, 'descr', d.descr, 'unida', d.unida, 'quantidade', q.quantidade, 'avulso', i.cdpro < 0,
        'habitual', (pf.cdfnr = a.cdfnr or a.cdfnr = any (c.so_cnpj)), 'novo', i.apos_abertura,
        'preco', k.preco, 'qtd_min', k.qtd_min, 'lances', coalesce(k.lances, 0),
        'total', k.preco * greatest(q.quantidade, coalesce(k.qtd_min, 0)),
        'status', case when k.preco is null then 'aguarda' when k.cego then 'cego'
                       when k.preco <= coalesce((select min(o.preco) from public.compras_cotacao o
                                                  where o.ciclo_id = c.id and o.cdpro = i.cdpro and o.cnpj <> a.cdfnr), k.preco)
                       then 'ganha' else 'perde' end)
        order by c.fecha_em, c.id, (pf.cdfnr = a.cdfnr or a.cdfnr = any (c.so_cnpj)) desc nulls last, d.descr)
      from ab c
      join public.compras_ciclo_item i on i.ciclo_id = c.id and i.retirado_em is null
      cross join lateral public.compras_item_descr(i.cdpro, c.id) d
      join public.compras_ciclo_qtd(c.id) q on q.cdpro = i.cdpro
      left join public.compras_produto_fornecedor pf on pf.cdpro = i.cdpro
      left join public.compras_cotacao k on k.ciclo_id = c.id and k.cdpro = i.cdpro and k.cnpj = a.cdfnr
      where (p_todos or pf.cdfnr = a.cdfnr or a.cdfnr = any (c.so_cnpj))), '[]'::jsonb))
  into r;
  return r;
end $function$;

create or replace function public.compras_cotar(p_cdpro integer, p_preco numeric default null, p_qtd_min numeric default null, p_ciclo integer default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare a public.compras_acesso; c public.compras_ciclo; k public.compras_cotacao;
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
  if p_preco is not null and p_preco <= 0 then raise exception 'Informe um preço maior que zero' using errcode = '22023'; end if;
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
  update public.compras_cotacao set atualizado_em = now(), atualizado_por = a.email
  where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr returning * into k;
  insert into public.compras_cotacao_hist (ciclo_id, cdpro, cnpj, preco, qtd_min, feito_por)
  values (c.id, p_cdpro, a.cdfnr, k.preco, k.qtd_min, a.email);
  return jsonb_build_object('ciclo', c.id, 'preco', k.preco, 'qtd_min', k.qtd_min, 'lances', k.lances, 'cego', k.cego);
end $function$;

insert into public.compras_acesso (email, nome, papel, cdfnr, ativo, criado_por)
values ('ricardo.medicinal+fornecedor2@gmail.com', 'FORNECEDOR TESTE 2', 'fornecedor', '99999999000272', true, 'ricardo@atendimentomedicinal.net')
on conflict (email) do update set nome = excluded.nome, papel = excluded.papel, cdfnr = excluded.cdfnr, ativo = true;
insert into public.compras_acesso_hist (alterado_por, antes, depois)
select 'ricardo@atendimentomedicinal.net', null, to_jsonb(a) from public.compras_acesso a where a.email = 'ricardo.medicinal+fornecedor2@gmail.com';
