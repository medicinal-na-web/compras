-- Intenção de compra entre farmácias: a farmácia informa a quantidade que quer de uma oferta (e uma
-- mensagem opcional); a intenção fica registrada e a farmácia que ofertou recebe e-mail pela mesma
-- fila do Portal de Compras (compras_email, tipo 'interesse', sem ciclo).

alter table public.compras_email alter column ciclo_id drop not null;
alter table public.compras_email drop constraint if exists compras_email_tipo_check;
alter table public.compras_email add constraint compras_email_tipo_check check (tipo in ('convite', 'inclusao', 'retirada', 'interesse'));
alter table public.compras_email alter column cnpj drop not null;

-- oferta vendida por inteiro fica com quantidade 0 (e encerrada)
alter table public.compras_oferta drop constraint if exists compras_oferta_quantidade_check;
alter table public.compras_oferta add constraint compras_oferta_quantidade_check check (quantidade >= 0);

create table if not exists public.compras_oferta_interesse (
  id         bigint generated always as identity primary key,
  oferta_id  bigint not null references public.compras_oferta (id),
  farmacia   text not null,
  email      text not null,
  quantidade numeric not null check (quantidade > 0),
  mensagem   text,
  criado_em  timestamptz not null default now(),
  email_id   bigint,
  status       text not null default 'pendente' check (status in ('pendente', 'vendida', 'nao_vendida')),
  qtd_vendida  numeric check (qtd_vendida > 0),
  valor_venda  numeric check (valor_venda > 0),
  concluido_em timestamptz,
  concluido_por text
);
create index if not exists compras_oferta_interesse_oferta on public.compras_oferta_interesse (oferta_id);
comment on table public.compras_oferta_interesse is
  'Intenção de compra de uma farmácia numa oferta de outra. Gera e-mail para quem ofertou. A vendedora marca vendida (com quantidade e valor) ou não vendida; venda concluída gera pontos.';

create or replace function public.compras_oferta_interesse(p_oferta bigint, p_quantidade numeric, p_mensagem text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; f text; o public.compras_oferta; eid bigint; iid bigint; msg text := nullif(btrim(coalesce(p_mensagem, '')), '');
begin
  a := public.compras_exige(array['admin', 'comprador', 'parceira']);
  f := public.compras_minha_farmacia(a);
  select * into o from public.compras_oferta where id = p_oferta and ativo and validade >= current_date;
  if o.id is null then raise exception 'Esta oferta não está mais disponível' using errcode = '22023'; end if;
  if o.farmacia = f then raise exception 'A oferta é da sua própria farmácia' using errcode = '22023'; end if;
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Informe a quantidade que deseja comprar' using errcode = '22023'; end if;
  if p_quantidade > o.quantidade then
    raise exception 'A oferta tem % %; informe até essa quantidade', o.quantidade, coalesce(o.unidade, '') using errcode = '22023';
  end if;
  insert into public.compras_email (ciclo_id, tipo, cnpj, para, assunto, corpo, status)
  values (null, 'interesse', null, array[o.email],
    format('Intenção de compra: %s quer %s %s de %s', f, trim(to_char(p_quantidade, 'FM999G999G990D###')), coalesce(o.unidade, ''), o.produto),
    format(E'Olá, %s.\n\nA farmácia %s tem interesse em comprar da sua oferta:\n\n- Produto: %s\n- Quantidade desejada: %s %s (ofertado: %s %s)\n- Validade: %s\n- Valor ofertado: R$ %s por unidade\n%s\nContato de quem quer comprar: %s\n\nResponda direto a esse contato para combinar a venda. Para atualizar ou encerrar a oferta:\nhttps://portalcompras.medicinalnaweb.com.br\n\nPortal de Compras · Medicinal',
      o.farmacia, f, o.produto, trim(to_char(p_quantidade, 'FM999G999G990D###')), coalesce(o.unidade, ''),
      trim(to_char(o.quantidade, 'FM999G999G990D###')), coalesce(o.unidade, ''), to_char(o.validade, 'DD/MM/YYYY'),
      replace(to_char(o.preco, 'FM999999990.00'), '.', ','),
      case when msg is not null then E'\nMensagem: ' || msg || E'\n' else '' end, a.email),
    'pendente')
  returning id into eid;
  insert into public.compras_oferta_interesse (oferta_id, farmacia, email, quantidade, mensagem, email_id)
  values (o.id, f, a.email, p_quantidade, msg, eid) returning id into iid;
  insert into public.compras_oferta_hist (oferta_id, acao, dados, feito_por)
  values (o.id, 'interesse', jsonb_build_object('farmacia', f, 'quantidade', p_quantidade, 'mensagem', msg), a.email);
  return jsonb_build_object('id', iid, 'oferta', o.id, 'farmacia_ofertante', o.farmacia, 'quantidade', p_quantidade);
end $$;

-- lista com as intenções: recebidas (nas minhas ofertas) e enviadas (minhas intenções)
create or replace function public.compras_ofertas_listar()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.compras_acesso; f text;
begin
  a := public.compras_exige(array['admin', 'comprador', 'parceira']);
  f := public.compras_minha_farmacia(a);
  return jsonb_build_object(
    'farmacia', f,
    'minhas', coalesce((
      select jsonb_agg(to_jsonb(o) || jsonb_build_object('vencida', o.validade < current_date,
               'interesses', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'farmacia', i.farmacia, 'email', i.email, 'quantidade', i.quantidade,
                                                                           'mensagem', i.mensagem, 'criado_em', i.criado_em, 'status', i.status,
                                                                           'qtd_vendida', i.qtd_vendida, 'valor_venda', i.valor_venda) order by i.status = 'pendente' desc, i.criado_em desc)
                                       from public.compras_oferta_interesse i where i.oferta_id = o.id), '[]'::jsonb))
             order by o.ativo desc, o.validade, o.produto)
      from public.compras_oferta o where o.farmacia = f
        and (o.ativo or o.encerrado_em > now() - interval '60 days')), '[]'::jsonb),
    'disponiveis', coalesce((
      select jsonb_agg(jsonb_build_object('id', o.id, 'farmacia', o.farmacia, 'contato', o.email, 'produto', o.produto,
               'unidade', o.unidade, 'quantidade', o.quantidade, 'validade', o.validade, 'preco', o.preco,
               'observacao', o.observacao, 'publicado_em', o.criado_em, 'atualizado_em', o.atualizado_em,
               'meu_interesse', (select jsonb_build_object('quantidade', i.quantidade, 'criado_em', i.criado_em)
                                 from public.compras_oferta_interesse i where i.oferta_id = o.id and i.farmacia = f
                                 order by i.criado_em desc limit 1))
             order by o.produto, o.preco)
      from public.compras_oferta o
      where o.ativo and o.validade >= current_date and o.farmacia <> f), '[]'::jsonb),
    'enviadas', coalesce((
      select jsonb_agg(jsonb_build_object('produto', o.produto, 'farmacia', o.farmacia, 'contato', o.email, 'unidade', o.unidade,
               'quantidade', i.quantidade, 'preco', o.preco, 'criado_em', i.criado_em,
               'email_status', (select e.status from public.compras_email e where e.id = i.email_id),
               'oferta_ativa', o.ativo and o.validade >= current_date, 'status', i.status, 'valor_venda', i.valor_venda) order by i.criado_em desc)
      from public.compras_oferta_interesse i join public.compras_oferta o on o.id = i.oferta_id
      where i.farmacia = f and i.criado_em > now() - interval '90 days'), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- venda concluída e pontos
-- Regra (Ricardo, 24/11/2026): a cada R$ 100 movimentados na plataforma, a farmácia que vendeu e a que
-- comprou ganham 1 ponto cada. Só vendas confirmadas pela vendedora contam. Pontos = acumulado ÷ 100,
-- arredondado para baixo (somando todas as vendas e compras, para não perder os centavos de cada uma).
-- Níveis: Bronze (0–49), Prata (50–199), Ouro (200–499), Diamante (500+).

create or replace function public.compras_oferta_concluir(p_interesse bigint, p_vendeu boolean,
                                                          p_quantidade numeric default null, p_valor numeric default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; f text; i public.compras_oferta_interesse; o public.compras_oferta; q numeric; v numeric;
begin
  a := public.compras_exige(array['admin', 'comprador', 'parceira']);
  f := public.compras_minha_farmacia(a);
  select * into i from public.compras_oferta_interesse where id = p_interesse for update;
  select * into o from public.compras_oferta where id = i.oferta_id for update;
  if i.id is null or o.farmacia <> f then raise exception 'Intenção % não encontrada nas suas ofertas', p_interesse using errcode = '22023'; end if;
  if i.status <> 'pendente' then raise exception 'Esta intenção já foi concluída' using errcode = '22023'; end if;
  if not p_vendeu then
    update public.compras_oferta_interesse set status = 'nao_vendida', concluido_em = now(), concluido_por = a.email where id = i.id;
    return jsonb_build_object('status', 'nao_vendida');
  end if;
  q := coalesce(p_quantidade, i.quantidade);
  v := coalesce(p_valor, round(q * o.preco, 2));
  if q <= 0 or v <= 0 then raise exception 'Informe a quantidade e o valor da venda' using errcode = '22023'; end if;
  if q > o.quantidade then raise exception 'A oferta tem só % %', o.quantidade, coalesce(o.unidade, '') using errcode = '22023'; end if;
  update public.compras_oferta_interesse set status = 'vendida', qtd_vendida = q, valor_venda = v, concluido_em = now(), concluido_por = a.email
  where id = i.id;
  update public.compras_oferta set quantidade = quantidade - q, atualizado_em = now(),
    ativo = (quantidade - q) > 0, encerrado_em = case when (quantidade - q) > 0 then null else now() end
  where id = o.id and quantidade - q >= 0;
  insert into public.compras_oferta_hist (oferta_id, acao, dados, feito_por)
  values (o.id, 'vendeu', jsonb_build_object('para', i.farmacia, 'quantidade', q, 'valor', v), a.email);
  return jsonb_build_object('status', 'vendida', 'quantidade', q, 'valor', v);
end $$;

create or replace function public.compras_nivel(p integer)
returns jsonb language sql immutable as $$
  select case when p >= 500 then jsonb_build_object('nivel', 'Diamante', 'de', 500, 'proximo', null, 'faltam', null)
              when p >= 200 then jsonb_build_object('nivel', 'Ouro', 'de', 200, 'proximo', 'Diamante', 'faltam', 500 - p)
              when p >= 50  then jsonb_build_object('nivel', 'Prata', 'de', 50, 'proximo', 'Ouro', 'faltam', 200 - p)
              else               jsonb_build_object('nivel', 'Bronze', 'de', 0, 'proximo', 'Prata', 'faltam', 50 - p) end;
$$;

create or replace function public.compras_pontos()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.compras_acesso; f text;
begin
  a := public.compras_exige(array['admin', 'comprador', 'parceira']);
  f := public.compras_minha_farmacia(a);
  return (
    with mov as (
      select o.farmacia, 'venda' tipo, i.valor_venda valor, i.concluido_em em from public.compras_oferta_interesse i join public.compras_oferta o on o.id = i.oferta_id where i.status = 'vendida'
      union all
      select i.farmacia, 'compra', i.valor_venda, i.concluido_em from public.compras_oferta_interesse i where i.status = 'vendida'
    ), farm as (
      select distinct btrim(nome) farmacia from public.compras_acesso where papel = 'parceira' and ativo
      union select 'Medicinal'
      union select farmacia from mov
    ), tot as (
      select fa.farmacia,
             coalesce(sum(m.valor) filter (where m.tipo = 'venda'), 0) vendido,
             coalesce(sum(m.valor) filter (where m.tipo = 'compra'), 0) comprado,
             floor(coalesce(sum(m.valor), 0) / 100)::integer pontos,
             floor(coalesce(sum(m.valor) filter (where m.em >= date_trunc('month', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo'), 0) / 100)::integer pontos_mes,
             count(m.*) filter (where m.tipo = 'venda') vendas, count(m.*) filter (where m.tipo = 'compra') compras
      from farm fa left join mov m on m.farmacia = fa.farmacia group by fa.farmacia
    ), rk as (
      select t.*, rank() over (order by pontos desc, vendido + comprado desc) pos, rank() over (order by pontos_mes desc) pos_mes from tot t
    )
    select jsonb_build_object(
      'farmacia', f,
      'eu', (select to_jsonb(r) || public.compras_nivel(r.pontos) || jsonb_build_object('movimentado', r.vendido + r.comprado,
                    'para_proximo_ponto', round(100 - mod(r.vendido + r.comprado, 100), 2)) from rk r where r.farmacia = f),
      'ranking', coalesce((select jsonb_agg(to_jsonb(r) || public.compras_nivel(r.pontos) order by r.pos, r.farmacia) from (select * from rk order by pos limit 20) r), '[]'::jsonb),
      'ranking_mes', coalesce((select jsonb_agg(jsonb_build_object('farmacia', r.farmacia, 'pontos_mes', r.pontos_mes, 'pos_mes', r.pos_mes) order by r.pos_mes, r.farmacia)
                               from (select * from rk where pontos_mes > 0 order by pos_mes limit 10) r), '[]'::jsonb)));
end $$;

alter table public.compras_oferta_interesse enable row level security;
revoke all on public.compras_oferta_interesse from anon, authenticated;
revoke all on function public.compras_oferta_interesse(bigint, numeric, text), public.compras_ofertas_listar(),
                       public.compras_oferta_concluir(bigint, boolean, numeric, numeric), public.compras_pontos(), public.compras_nivel(integer)
  from public, anon, authenticated;
grant execute on function public.compras_oferta_interesse(bigint, numeric, text), public.compras_ofertas_listar(),
                          public.compras_oferta_concluir(bigint, boolean, numeric, numeric), public.compras_pontos()
  to authenticated;
