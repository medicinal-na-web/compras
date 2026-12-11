-- Ciclo de compras v3 (Ricardo, 11/12/2026):
--  * Duas etapas: 1 · Produtos (lista + inclusões à mão) e 2 · Lançar. O ciclo em montagem (rascunho) é único;
--    ciclos lançados (abertos) podem ser vários ao mesmo tempo.
--  * O rascunho espelha a tela: compras_ciclo_sincronizar(cdpros) deixa no rascunho exatamente os itens ativos
--    da tela, mais os incluídos à mão (manual = true), que não são tocados pela sincronização.
--  * Fornecedor: vê os itens de todos os ciclos abertos; compras_cotar recebe o ciclo.
--  * Negociação: o comprador pode escolher outro fornecedor que não o de menor preço (compras_ciclo_escolha);
--    "Fechar ciclo" = compras_ciclo_travar.

drop index if exists public.compras_ciclo_um_ativo;
create unique index if not exists compras_ciclo_um_rascunho on public.compras_ciclo ((true)) where status = 'montagem';

alter table public.compras_ciclo_item add column if not exists manual boolean not null default false;
comment on column public.compras_ciclo_item.manual is 'Incluído à mão (produto do cadastro fora da tela ou item não cadastrado): a sincronização com a tela não o remove.';

-- o ciclo que recebe itens agora é sempre o rascunho (em montagem)
create or replace function public.compras_ciclo_ativo()
returns public.compras_ciclo language sql stable security definer set search_path = public as $$
  select * from public.compras_ciclo where status = 'montagem' limit 1;
$$;

create or replace function public.compras_ciclo_para_incluir(p_email text)
returns public.compras_ciclo language plpgsql security definer set search_path = public as $$
declare c public.compras_ciclo;
begin
  c := public.compras_ciclo_ativo();
  if c.id is null then
    insert into public.compras_ciclo (criado_por) values (p_email) returning * into c;
  end if;
  return c;
end $$;

-- rascunho = itens ativos da tela (+ os incluídos à mão)
create or replace function public.compras_ciclo_sincronizar(p_cdpros integer[])
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo; tirados integer; novos integer;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  c := public.compras_ciclo_para_incluir(a.email);
  delete from public.compras_ciclo_item
  where ciclo_id = c.id and not manual and cdpro <> all (coalesce(p_cdpros, '{}'));
  get diagnostics tirados = row_count;
  insert into public.compras_ciclo_item (ciclo_id, cdpro, incluido_por)
  select c.id, x, a.email from (select distinct unnest(p_cdpros) x) s
  where exists (select 1 from public.compras_produto p where p.cdpro = s.x)
  on conflict (ciclo_id, cdpro) do nothing;
  get diagnostics novos = row_count;
  return jsonb_build_object('ciclo', c.id, 'entraram', novos, 'sairam', tirados,
    'itens', (select count(*) from public.compras_ciclo_item where ciclo_id = c.id),
    'manuais', (select count(*) from public.compras_ciclo_item where ciclo_id = c.id and manual));
end $$;

create or replace function public.compras_ciclo_incluir(p_cdpro integer, p_quantidade numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if not exists (select 1 from public.compras_produto where cdpro = p_cdpro) then
    raise exception 'Produto % não está no cadastro', p_cdpro using errcode = '22023';
  end if;
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Informe a quantidade' using errcode = '22023'; end if;
  c := public.compras_ciclo_para_incluir(a.email);
  insert into public.compras_ciclo_item (ciclo_id, cdpro, incluido_por, quantidade, manual)
  values (c.id, p_cdpro, a.email, p_quantidade, true)
  on conflict (ciclo_id, cdpro) do update set quantidade = excluded.quantidade, manual = true;
  return jsonb_build_object('ciclo', c.id, 'cdpro', p_cdpro);
end $$;

create or replace function public.compras_ciclo_avulso(p_descr text, p_unida text, p_quantidade numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo; cd integer;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if coalesce(btrim(p_descr), '') = '' then raise exception 'Informe a descrição do item' using errcode = '22023'; end if;
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Informe a quantidade' using errcode = '22023'; end if;
  c := public.compras_ciclo_para_incluir(a.email);
  cd := -nextval('public.compras_avulso_seq')::integer;
  insert into public.compras_ciclo_item (ciclo_id, cdpro, incluido_por, quantidade, descr_avulsa, unida_avulsa, manual)
  values (c.id, cd, a.email, p_quantidade, upper(btrim(p_descr)), nullif(upper(btrim(coalesce(p_unida, ''))), ''), true);
  return jsonb_build_object('ciclo', c.id, 'cdpro', cd);
end $$;

-- retirar do rascunho (usado no painel de incluídos à mão)
create or replace function public.compras_ciclo_retirar(p_cdpro integer)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  c := public.compras_ciclo_ativo();
  delete from public.compras_ciclo_item where ciclo_id = c.id and cdpro = p_cdpro;
  if not found then raise exception 'O item % não está no ciclo em montagem', p_cdpro using errcode = '22023'; end if;
  return jsonb_build_object('ciclo', c.id, 'status', c.status, 'cdpro', p_cdpro);
end $$;

-- ---------------------------------------------------------------- fornecedor: todos os ciclos abertos

create or replace function public.compras_cotacao_listar(p_todos boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.compras_acesso; r jsonb;
begin
  a := public.compras_exige(array['fornecedor']);
  with ab as (select * from public.compras_ciclo where status = 'aberto')
  select jsonb_build_object(
    'ciclos', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'fecha_em', fecha_em, 'fechada', fecha_em <= now()) order by fecha_em, id) from ab), '[]'::jsonb),
    'ciclo', (select min(id) from ab),
    'fecha_em', (select min(fecha_em) from ab where fecha_em > now()),
    'fechada', not exists (select 1 from ab where fecha_em > now()) and exists (select 1 from ab),
    'itens', coalesce((
      select jsonb_agg(jsonb_build_object(
        'ciclo', c.id, 'fecha_em', c.fecha_em, 'fechada', c.fecha_em <= now(),
        'cdpro', i.cdpro, 'descr', d.descr, 'unida', d.unida, 'quantidade', q.quantidade, 'avulso', i.cdpro < 0,
        'habitual', pf.cdfnr = a.cdfnr, 'novo', i.apos_abertura,
        'preco', k.preco, 'qtd_min', k.qtd_min, 'lances', coalesce(k.lances, 0),
        'total', k.preco * greatest(q.quantidade, coalesce(k.qtd_min, 0)),
        'status', case when k.preco is null then 'aguarda' when k.cego then 'cego'
                       when k.preco <= coalesce((select min(o.preco) from public.compras_cotacao o
                                                  where o.ciclo_id = c.id and o.cdpro = i.cdpro and o.cnpj <> a.cdfnr), k.preco)
                       then 'ganha' else 'perde' end)
        order by c.fecha_em, c.id, (pf.cdfnr = a.cdfnr) desc nulls last, d.descr)
      from ab c
      join public.compras_ciclo_item i on i.ciclo_id = c.id and i.retirado_em is null
      cross join lateral public.compras_item_descr(i.cdpro, c.id) d
      join public.compras_ciclo_qtd(c.id) q on q.cdpro = i.cdpro
      left join public.compras_produto_fornecedor pf on pf.cdpro = i.cdpro
      left join public.compras_cotacao k on k.ciclo_id = c.id and k.cdpro = i.cdpro and k.cnpj = a.cdfnr
      where (p_todos or pf.cdfnr = a.cdfnr)), '[]'::jsonb))
  into r;
  return r;
end $$;

drop function if exists public.compras_cotar(integer, numeric, numeric);
create or replace function public.compras_cotar(p_cdpro integer, p_preco numeric default null, p_qtd_min numeric default null, p_ciclo integer default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo; k public.compras_cotacao;
begin
  a := public.compras_exige(array['fornecedor']);
  select cc.* into c from public.compras_ciclo cc
  where cc.status = 'aberto' and (p_ciclo is null or cc.id = p_ciclo)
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
end $$;

-- ---------------------------------------------------------------- negociação: escolha do fornecedor

create table if not exists public.compras_ciclo_escolha (
  ciclo_id      integer not null references public.compras_ciclo (id),
  cdpro         integer not null,
  cnpj          text not null,
  escolhido_por text not null,
  escolhido_em  timestamptz not null default now(),
  primary key (ciclo_id, cdpro)
);
comment on table public.compras_ciclo_escolha is 'Fornecedor escolhido pelo comprador para um item, quando não é o de menor preço. Sem linha = vale o menor preço.';

create table if not exists public.compras_ciclo_escolha_hist (
  id        bigint generated always as identity primary key,
  ciclo_id  integer not null,
  cdpro     integer not null,
  cnpj      text,
  feito_por text not null,
  feito_em  timestamptz not null default now()
);

create or replace function public.compras_negociacao_escolher(p_ciclo integer, p_cdpro integer, p_cnpj text)
returns void language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if exists (select 1 from public.compras_ciclo where id = p_ciclo and status = 'travado') then
    raise exception 'O ciclo % já foi fechado', p_ciclo using errcode = '22023';
  end if;
  if p_cnpj is null then
    delete from public.compras_ciclo_escolha where ciclo_id = p_ciclo and cdpro = p_cdpro;
  else
    if not exists (select 1 from public.compras_cotacao where ciclo_id = p_ciclo and cdpro = p_cdpro and cnpj = p_cnpj and preco is not null) then
      raise exception 'Esse fornecedor não cotou o item' using errcode = '22023';
    end if;
    insert into public.compras_ciclo_escolha (ciclo_id, cdpro, cnpj, escolhido_por) values (p_ciclo, p_cdpro, p_cnpj, a.email)
    on conflict (ciclo_id, cdpro) do update set cnpj = excluded.cnpj, escolhido_por = excluded.escolhido_por, escolhido_em = now();
  end if;
  insert into public.compras_ciclo_escolha_hist (ciclo_id, cdpro, cnpj, feito_por) values (p_ciclo, p_cdpro, p_cnpj, a.email);
end $$;

create or replace function public.compras_negociacao(p_ciclo integer default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.compras_ciclo;
begin
  perform public.compras_exige(array['admin', 'comprador']);
  select * into c from public.compras_ciclo
  where id = coalesce(p_ciclo, (select id from public.compras_ciclo where status <> 'montagem' order by (status = 'aberto') desc, fecha_em, id desc limit 1));
  if c.id is null then return jsonb_build_object('ciclo', null, 'ciclos', '[]'::jsonb, 'itens', '[]'::jsonb, 'fornecedores', '[]'::jsonb); end if;
  return (
    with it as (
      select i.cdpro, d.descr, d.unida, i.cdpro < 0 avulso, l.lista, q.quantidade,
             coalesce(nullif(p.prcomn, 0), p.prcom) preco_ref
      from public.compras_ciclo_item i
      cross join lateral public.compras_item_descr(i.cdpro, c.id) d
      join public.compras_ciclo_qtd(c.id) q on q.cdpro = i.cdpro
      left join public.compras_produto p on p.cdpro = i.cdpro
      left join public.compras_lista l on l.cdpro = i.cdpro
      where i.ciclo_id = c.id and i.retirado_em is null
    ), cot as (
      select k.cdpro, k.cnpj, coalesce(f.fantasia, f.razao, public.compras_nome_fornecedor(k.cnpj)) fornecedor, k.preco, k.qtd_min, k.lances, k.cego, k.atualizado_em,
             k.preco * greatest(it.quantidade, coalesce(k.qtd_min, 0)) total,
             row_number() over (partition by k.cdpro order by k.preco, k.atualizado_em) pos
      from public.compras_cotacao k join it on it.cdpro = k.cdpro
      left join public.compras_fornecedor f on f.cnpj = k.cnpj
      where k.ciclo_id = c.id and k.preco is not null
    ), esc as (
      -- escolhido = escolha do comprador (se ainda cotada) ou o menor preço
      select it.cdpro, coalesce((select e.cnpj from public.compras_ciclo_escolha e join cot on cot.cdpro = e.cdpro and cot.cnpj = e.cnpj
                                  where e.ciclo_id = c.id and e.cdpro = it.cdpro),
                                (select cnpj from cot where cot.cdpro = it.cdpro and pos = 1)) cnpj,
             exists (select 1 from public.compras_ciclo_escolha e where e.ciclo_id = c.id and e.cdpro = it.cdpro) manual
      from it
    ), item as (
      select it.*, (select count(*) from cot where cot.cdpro = it.cdpro) n_cot,
             (select row_to_json(x) from (select cnpj, fornecedor, preco, total, qtd_min from cot where cot.cdpro = it.cdpro and pos = 1) x) menor,
             (select row_to_json(x) from (select cot.cnpj, fornecedor, preco, total, qtd_min, pos from cot join esc on esc.cdpro = cot.cdpro and esc.cnpj = cot.cnpj where cot.cdpro = it.cdpro) x) escolhido,
             (select manual from esc where esc.cdpro = it.cdpro) escolha_manual,
             (select preco from cot where cot.cdpro = it.cdpro and pos = 2) segundo,
             coalesce((select jsonb_agg(jsonb_build_object('cnpj', cnpj, 'fornecedor', fornecedor, 'preco', preco, 'qtd_min', qtd_min, 'lances', lances,
                                                           'reduziu', cego, 'total', total, 'atualizado_em', atualizado_em, 'pos', pos) order by pos)
                       from cot where cot.cdpro = it.cdpro), '[]'::jsonb) cotacoes
      from it
    )
    select jsonb_build_object(
      'ciclo', jsonb_build_object('id', c.id, 'status', c.status, 'aberto_em', c.aberto_em, 'fecha_em', c.fecha_em, 'travado_em', c.travado_em,
                                  'fechado_para_fornecedor', c.fecha_em is not null and c.fecha_em <= now()),
      'ciclos', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'status', x.status, 'fecha_em', x.fecha_em,
                   'itens', (select count(*) from public.compras_ciclo_item i where i.ciclo_id = x.id and i.retirado_em is null))
                 order by (x.status = 'aberto') desc, x.fecha_em, x.id desc), '[]') from public.compras_ciclo x where x.status <> 'montagem'),
      'itens', coalesce((select jsonb_agg(jsonb_build_object(
          'cdpro', cdpro, 'descr', descr, 'unida', unida, 'avulso', avulso, 'lista', lista, 'quantidade', quantidade,
          'preco_ref', preco_ref, 'total_ref', preco_ref * quantidade, 'n_cot', n_cot, 'menor', menor, 'escolhido', escolhido,
          'escolha_manual', escolha_manual, 'segundo', segundo, 'cotacoes', cotacoes) order by (menor is null), descr) from item), '[]'::jsonb),
      'fornecedores', coalesce((select jsonb_agg(x order by (x ->> 'total')::numeric desc nulls last) from (
          select jsonb_build_object('cnpj', cot.cnpj, 'fornecedor', min(cot.fornecedor), 'itens_cotados', count(*),
                                    'itens_menor', count(*) filter (where pos = 1),
                                    'itens', count(*) filter (where esc.cnpj is not null),
                                    'total', coalesce(sum(cot.total) filter (where esc.cnpj is not null), 0),
                                    'ultima', max(cot.atualizado_em)) x
          from cot left join esc on esc.cdpro = cot.cdpro and esc.cnpj = cot.cnpj
          group by cot.cnpj) s), '[]'::jsonb)));
end $$;

alter table public.compras_ciclo_escolha      enable row level security;
alter table public.compras_ciclo_escolha_hist enable row level security;
revoke all on public.compras_ciclo_escolha, public.compras_ciclo_escolha_hist from anon, authenticated;

revoke all on function public.compras_ciclo_sincronizar(integer[]), public.compras_ciclo_incluir(integer, numeric),
                       public.compras_ciclo_avulso(text, text, numeric), public.compras_ciclo_retirar(integer),
                       public.compras_cotacao_listar(boolean), public.compras_cotar(integer, numeric, numeric, integer),
                       public.compras_negociacao_escolher(integer, integer, text), public.compras_negociacao(integer),
                       public.compras_ciclo_ativo(), public.compras_ciclo_para_incluir(text)
  from public, anon, authenticated;
grant execute on function public.compras_ciclo_sincronizar(integer[]), public.compras_ciclo_incluir(integer, numeric),
                          public.compras_ciclo_avulso(text, text, numeric), public.compras_ciclo_retirar(integer),
                          public.compras_cotacao_listar(boolean), public.compras_cotar(integer, numeric, numeric, integer),
                          public.compras_negociacao_escolher(integer, integer, text), public.compras_negociacao(integer)
  to authenticated;
