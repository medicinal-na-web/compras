-- Negociação: um pedido por fornecedor dentro do ciclo.
-- "Pedido fechado" guarda os itens que o fornecedor ganhou (cópia), fixa a escolha desses itens,
-- impede o fornecedor de mexer nos preços do ciclo e enfileira o e-mail com o pedido.

create table if not exists public.compras_ciclo_pedido (
  ciclo_id    integer not null references public.compras_ciclo (id),
  cnpj        text not null,
  fechado_em  timestamptz not null default now(),
  fechado_por text not null,
  itens       jsonb not null,
  total       numeric not null,
  email_id    bigint references public.compras_email (id),
  primary key (ciclo_id, cnpj)
);
comment on table public.compras_ciclo_pedido is 'Pedido fechado de um fornecedor num ciclo: cópia dos itens ganhos (cdpro, descr, unida, quantidade, preco, qtd_min, total) no momento do fechamento.';

create table if not exists public.compras_ciclo_pedido_hist (
  id        bigint generated always as identity primary key,
  ciclo_id  integer not null,
  cnpj      text not null,
  acao      text not null check (acao in ('fechado', 'reaberto')),
  itens     jsonb,
  total     numeric,
  feito_por text not null,
  feito_em  timestamptz not null default now()
);

alter table public.compras_ciclo_pedido      enable row level security;
alter table public.compras_ciclo_pedido_hist enable row level security;
revoke all on public.compras_ciclo_pedido, public.compras_ciclo_pedido_hist from anon, authenticated;

-- número no formato brasileiro (1.234,56); p_casas nulo = até 4 casas, sem zeros à direita
create or replace function public.compras_num_br(p numeric, p_casas integer default 2)
returns text language sql immutable set search_path = public as $$
  select translate(
           case when p_casas is null then rtrim(rtrim(to_char(p, 'FM999,999,999,990.0000'), '0'), '.')
                else to_char(round(p, p_casas), 'FM999,999,999,990.' || repeat('0', p_casas)) end,
           ',.', '.,');
$$;

alter table public.compras_email drop constraint if exists compras_email_tipo_check;
alter table public.compras_email add constraint compras_email_tipo_check check (tipo in ('convite', 'inclusao', 'retirada', 'interesse', 'pedido'));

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
             (select pf.cnpj from public.compras_ciclo_pedido pf
               where pf.ciclo_id = c.id and pf.itens @> jsonb_build_array(jsonb_build_object('cdpro', it.cdpro))) pedido_fechado,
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
          'escolha_manual', escolha_manual, 'pedido_fechado', pedido_fechado, 'segundo', segundo, 'cotacoes', cotacoes) order by (menor is null), descr) from item), '[]'::jsonb),
      'fornecedores', coalesce((select jsonb_agg(x order by (x ->> 'total')::numeric desc nulls last) from (
          select jsonb_build_object('cnpj', cot.cnpj, 'fornecedor', min(cot.fornecedor), 'itens_cotados', count(*),
                                    'itens_menor', count(*) filter (where pos = 1),
                                    'itens', count(*) filter (where esc.cnpj is not null),
                                    'total', coalesce(sum(cot.total) filter (where esc.cnpj is not null), 0),
                                    'ultima', max(cot.atualizado_em)) x
          from cot left join esc on esc.cdpro = cot.cdpro and esc.cnpj = cot.cnpj
          group by cot.cnpj) s), '[]'::jsonb),
      'pedidos', coalesce((select jsonb_agg(jsonb_build_object('cnpj', p.cnpj, 'fechado_em', p.fechado_em, 'fechado_por', p.fechado_por,
                    'total', p.total, 'itens', jsonb_array_length(p.itens), 'email', e.status, 'email_para', e.para) order by p.fechado_em)
                  from public.compras_ciclo_pedido p left join public.compras_email e on e.id = p.email_id
                  where p.ciclo_id = c.id), '[]'::jsonb)));
end $$;

create or replace function public.compras_negociacao_fechar_pedido(p_ciclo integer, p_cnpj text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo; n jsonb; its jsonb; tot numeric; para text[]; nome text;
        corpo text; assunto text; eid bigint; lista text;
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

  -- fixa a escolha: cotações mais baratas que cheguem depois não mudam este pedido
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
  assunto := format('Medicinal: pedido fechado · ciclo %s', p_ciclo);
  corpo := format(E'Olá, %s.\n\nFechamos o seu pedido do ciclo %s de compras da Medicinal. Você ganhou %s %s:\n\n%s\n\nTotal do pedido: R$ %s\n\n'
                  || E'Os preços e quantidades acima são os da sua cotação no portal. Em breve enviaremos o pedido formal.\n'
                  || E'Portal de Compras: https://portalcompras.medicinalnaweb.com.br\n\nEquipe de Compras · Medicinal',
                  nome, p_ciclo, jsonb_array_length(its), case when jsonb_array_length(its) = 1 then 'item' else 'itens' end,
                  lista, public.compras_num_br(tot));
  insert into public.compras_email (ciclo_id, tipo, cnpj, para, assunto, corpo, itens, status)
  values (p_ciclo, 'pedido', p_cnpj, para, assunto, corpo,
          (select array_agg((x ->> 'cdpro')::int) from jsonb_array_elements(its) x),
          case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end)
  returning id into eid;

  insert into public.compras_ciclo_pedido (ciclo_id, cnpj, fechado_por, itens, total, email_id)
  values (p_ciclo, p_cnpj, a.email, its, tot, eid);
  insert into public.compras_ciclo_pedido_hist (ciclo_id, cnpj, acao, itens, total, feito_por)
  values (p_ciclo, p_cnpj, 'fechado', its, tot, a.email);
  return jsonb_build_object('itens', jsonb_array_length(its), 'total', tot, 'email', case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end, 'para', para);
end $$;

create or replace function public.compras_negociacao_reabrir_pedido(p_ciclo integer, p_cnpj text)
returns void language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; p public.compras_ciclo_pedido;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  delete from public.compras_ciclo_pedido where ciclo_id = p_ciclo and cnpj = p_cnpj returning * into p;
  if p.ciclo_id is null then raise exception 'Esse pedido não está fechado' using errcode = '22023'; end if;
  insert into public.compras_ciclo_pedido_hist (ciclo_id, cnpj, acao, itens, total, feito_por)
  values (p_ciclo, p_cnpj, 'reaberto', p.itens, p.total, a.email);
end $$;

-- escolha: itens de pedido fechado ficam fixos
create or replace function public.compras_negociacao_escolher(p_ciclo integer, p_cdpro integer, p_cnpj text)
returns void language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if exists (select 1 from public.compras_ciclo where id = p_ciclo and status = 'travado') then
    raise exception 'O ciclo % já foi fechado', p_ciclo using errcode = '22023';
  end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo and itens @> jsonb_build_array(jsonb_build_object('cdpro', p_cdpro))) then
    raise exception 'Este item está num pedido já fechado. Reabra o pedido do fornecedor para trocar.' using errcode = '22023';
  end if;
  if p_cnpj is not null and exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo and cnpj = p_cnpj) then
    raise exception 'O pedido desse fornecedor já foi fechado. Reabra o pedido para incluir itens.' using errcode = '22023';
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

-- fornecedor com pedido fechado não altera mais preços no ciclo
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
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = c.id and cnpj = a.cdfnr) then
    raise exception 'Seu pedido deste ciclo já foi fechado pela Medicinal. Não é mais possível alterar.' using errcode = '22023';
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

revoke all on function public.compras_negociacao_fechar_pedido(integer, text), public.compras_negociacao_reabrir_pedido(integer, text)
  from public, anon, authenticated;
grant execute on function public.compras_negociacao_fechar_pedido(integer, text), public.compras_negociacao_reabrir_pedido(integer, text)
  to authenticated;
