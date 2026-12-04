-- Aba "Vencimentos" do portal (pedido do Ricardo, 01/12/2026): lotes próximos do vencimento e lotes que
-- o consumo não vai esgotar antes de vencer.
--
-- Carga nova: compras_lote = lotes com saldo da FC03140 (filial, produto, lote, validade, saldo),
-- sql/formula-certa/compras_lote.sql, conjunto 'lote' do workflow n8n de carga.
--
-- Cálculo (compras_vencimentos), por produto, somando as duas filiais:
--   consumo por dia = media_consumo_diario da compras_lista ((30d + 90d) / 120, o mesmo da lista de compras)
--   os lotes são consumidos na ordem da validade (primeiro o que vence primeiro); lotes com a mesma
--   validade (ex.: o mesmo lote nas duas filiais) dividem o consumo na proporção do saldo
--   o que dá para consumir de um lote até vencer = consumo/dia × dias até a validade − saldo dos lotes que vencem antes
--   (lotes já vencidos não entram nessa fila: não serão consumidos)
--   sobra = saldo do lote − o que dá para consumir (entre 0 e o saldo): é o que deve vencer no estoque
-- Situação: vencido (validade já passou) · vai sobrar (sobra > 0) · próximo (vence dentro da janela, sem sobra).

create table if not exists public.compras_lote (
  cdfil     integer not null,
  cdpro     integer not null,
  nrlot     text    not null default '',
  validade  date    not null,
  saldo     numeric not null,
  synced_at timestamptz not null default now(),
  primary key (cdfil, cdpro, nrlot, validade)
);
create index if not exists compras_lote_cdpro on public.compras_lote (cdpro, validade);
comment on table public.compras_lote is
  'FIREBIRD - lotes com saldo positivo e validade (FC03140), por filial. sql/formula-certa/compras_lote.sql.';

create or replace function public.compras_carga_lote(p_linhas jsonb, p_carga timestamptz)
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  insert into public.compras_lote (cdfil, cdpro, nrlot, validade, saldo, synced_at)
  select "CDFIL", "CDPRO", coalesce(trim("NRLOT"), ''), "DTVAL"::date, sum("ESTAT"), p_carga
  from jsonb_to_recordset(p_linhas) as x("CDFIL" integer, "CDPRO" integer, "NRLOT" text, "DTVAL" text, "ESTAT" numeric)
  where "CDFIL" is not null and "CDPRO" is not null and coalesce("DTVAL", '') <> '' and "ESTAT" > 0
  group by 1, 2, 3, 4
  on conflict (cdfil, cdpro, nrlot, validade) do update set saldo = excluded.saldo, synced_at = excluded.synced_at;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.compras_carga_fechar(p_tabela text, p_carga timestamptz, p_total integer)
returns jsonb language plpgsql security definer set search_path = public as $$
declare tabela text; recebidas integer; apagadas integer := 0;
begin
  tabela := case p_tabela
    when 'produto' then 'compras_produto' when 'estoque' then 'compras_estoque'
    when 'consumo' then 'DataSet_Compras_12110_18100'
    when 'fornecedor' then 'compras_fornecedor' when 'produto_fornecedor' then 'compras_produto_fornecedor'
    when 'consumo180' then 'compras_consumo180' when 'fornecedor_item' then 'compras_fornecedor_item'
    when 'lote' then 'compras_lote' end;
  if tabela is null then raise exception 'Tabela de carga desconhecida: %', p_tabela; end if;
  execute format('select count(*) from public.%I where synced_at = $1', tabela) into recebidas using p_carga;
  if recebidas <> p_total then
    return jsonb_build_object('tabela', tabela, 'ok', false, 'esperadas', p_total, 'recebidas', recebidas);
  end if;
  execute format('delete from public.%I where synced_at <> $1', tabela) using p_carga;
  get diagnostics apagadas = row_count;
  return jsonb_build_object('tabela', tabela, 'ok', true, 'recebidas', recebidas, 'apagadas', apagadas);
end $$;

-- p_janela: só entram lotes que vencem em até p_janela dias (e os já vencidos); 3650 = qualquer validade
create or replace function public.compras_vencimentos(p_janela integer default 90)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.compras_acesso; vp boolean; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  a := public.compras_exige(array['admin', 'comprador', 'producao']);
  vp := a.papel <> 'producao';
  if p_janela is null or p_janela < 0 or p_janela > 3650 then
    raise exception 'Janela deve ficar entre 0 e 3650 dias' using errcode = '22023';
  end if;
  return (
    with base as (
      select lt.cdfil, lt.cdpro, lt.nrlot, lt.validade, lt.saldo,
             l.descr, l.unida, l.situa, l.lista, l.comprar, l.quantidade_compra,
             coalesce(l.media_consumo_diario, 0) as c,
             coalesce(nullif(l.prcomn, 0), l.prcom, 0) as preco,
             lt.validade - hoje as dias
      from public.compras_lote lt
      join public.compras_lista l on l.cdpro = lt.cdpro
      where lt.saldo >= 0.01   -- restos de fracionamento (0,00001 etc.) ficam de fora
    ),
    lotes as (
      -- grupo = lotes do produto com a mesma validade (ex.: mesmo lote nas duas filiais): dividem o consumo
      -- na proporção do saldo. antes = saldo dos lotes ainda válidos que vencem antes do grupo.
      select b.*,
             sum(saldo) over (partition by cdpro, validade) as grupo,
             coalesce(sum(case when validade >= hoje then saldo else 0 end)
                      over (partition by cdpro order by validade range between unbounded preceding and current row), 0)
               - case when validade >= hoje then sum(saldo) over (partition by cdpro, validade) else 0 end as antes
      from base b
    ),
    calc as (
      select x.*,
             case when dias < 0 then saldo
                  -- sobra abaixo de 0,0005 (aparece como 0,000) conta como zero
                  else (select case when s < 0.0005 then 0 else s end
                        from (select saldo - saldo / grupo * greatest(least(c * dias - antes, grupo), 0) as s) z) end as sobra
      from lotes x
    ),
    sit as (
      select calc.*,
             case when dias < 0 then 'vencido' when dias > p_janela then null when sobra > 0 then 'sobra' else 'proximo' end as situacao
      from calc
    )
    select jsonb_build_object(
      'hoje', hoje, 'janela', p_janela,
      'atualizado_em', (select max(synced_at) from public.compras_lote),
      'lotes', coalesce(jsonb_agg(jsonb_build_object(
        'cdpro', cdpro, 'descr', descr, 'unida', unida, 'situa', situa, 'lista', lista,
        'filial', cdfil, 'lote', nullif(nrlot, ''), 'validade', validade, 'dias', dias,
        'saldo', saldo, 'consumo_dia', round(c, 4),
        'consome', round(saldo - sobra, 3), 'sobra', round(sobra, 3),
        'zera_em', case when c > 0 then round((antes + grupo) / c) end,
        'comprar', comprar, 'qtd_compra', quantidade_compra,
        'preco', case when vp then preco end,
        'valor_sobra', case when vp then round(sobra * preco, 2) end,
        'situacao', situacao)
        order by case situacao when 'vencido' then 0 when 'sobra' then 1 else 2 end, validade, descr), '[]'::jsonb))
    from sit where situacao is not null);
end $$;

alter table public.compras_lote enable row level security;
revoke all on public.compras_lote from anon, authenticated;
revoke all on function public.compras_carga_lote(jsonb, timestamptz), public.compras_carga_fechar(text, timestamptz, integer),
                       public.compras_vencimentos(integer)
  from public, anon, authenticated;
grant execute on function public.compras_carga_lote(jsonb, timestamptz), public.compras_carga_fechar(text, timestamptz, integer)
  to service_role;
grant execute on function public.compras_vencimentos(integer) to authenticated;
