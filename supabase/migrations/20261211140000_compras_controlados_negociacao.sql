-- 1) Listas 1 e 2 voltam a ter a condição dos controlados do Power BI (Ricardo, 11/12/2026):
--    controlado só entra com DiasConsumo (F2) <= 30 E DiasConsumo (F1 × peso + F2) < 45.
-- 2) Negociação: compras_negociacao(p_ciclo) mostra ao comprador todos os itens cotados do ciclo, com todas as
--    cotações por fornecedor (preço, quantidade mínima, lances, total), o menor preço e quem o deu, e o
--    resumo por fornecedor (itens em que tem o menor preço e o valor).

create or replace view public.compras_lista with (security_invoker = true) as
with par as (
  select * from public.compras_parametro where id
),
base as (
  select p.cdpro, p.descr, p.situa, p.unida,
         coalesce(p.prcom, 0)  as prcom,
         coalesce(p.prcomn, 0) as prcomn,
         case when coalesce(trim(p.porta), '') = '' then 0 else 1 end as controlado,
         coalesce(e.estoque_filial1, 0) as estoque_filial1,
         coalesce(e.estoque_filial2, 0) as estoque_filial2,
         coalesce(c."ConsolidadoCusto90D", 0)      as custo_90d,
         coalesce(c."ConsolidadoFisico30D", 0)     as fisico_30d,
         coalesce(c."ConsolidadoFisico90D", 0)     as fisico_90d,
         coalesce(c."ConsolidadoFrequencia90D", 0)::numeric as frequencia_90d
  from public.compras_produto p
  cross join par
  left join public.compras_estoque e on e.cdpro = p.cdpro
  left join public."DataSet_Compras_12110_18100" c on c."CDPRO" = p.cdpro
  where p.grupo = par.grupo and p.setor = par.setor
),
participacao as (
  select b.*,
         coalesce(custo_90d      / nullif(sum(custo_90d)      over (), 0), 0) as part_financeiro,
         coalesce(fisico_90d     / nullif(sum(fisico_90d)     over (), 0), 0) as part_fisico,
         coalesce(frequencia_90d / nullif(sum(frequencia_90d) over (), 0), 0) as part_frequencia
  from base b
),
-- acumulado = soma das participações com rank <= o do produto (empates entram juntos, como no RANKX)
acumulado as (
  select pa.*,
         sum(part_financeiro) over (order by part_financeiro desc range between unbounded preceding and current row) as acum_financeiro,
         sum(part_fisico)     over (order by part_fisico     desc range between unbounded preceding and current row) as acum_fisico,
         sum(part_frequencia) over (order by part_frequencia desc range between unbounded preceding and current row) as acum_frequencia
  from participacao pa
),
curvas as (
  select a.*,
         case when acum_financeiro < par.corte_curva_a then 3 when acum_financeiro < par.corte_curva_b then 2 else 1 end as nota_financeiro,
         case when acum_fisico     < par.corte_curva_a then 3 when acum_fisico     < par.corte_curva_b then 2 else 1 end as nota_fisico,
         case when acum_frequencia < par.corte_curva_a then 3 when acum_frequencia < par.corte_curva_b then 2 else 1 end as nota_frequencia,
         (fisico_30d + fisico_90d) / 120.0 as media_consumo_diario
  from acumulado a cross join par
),
cobertura as (
  select c.*,
         nota_financeiro + nota_fisico + nota_frequencia as nota,
         (estoque_filial1 * par.peso_estoque_filial1 + estoque_filial2) / nullif(media_consumo_diario, 0) as dias_consumo_geral,
         estoque_filial2 / nullif(media_consumo_diario, 0) as dias_consumo_filial2,
         estoque_filial1 / nullif(media_consumo_diario, 0) as dias_consumo_filial1
  from curvas c cross join par
),
indicacao as (
  select co.*,
         case
           when nota >= 8 then 1
           when nota >= 6 then 2
           when nota = 5  then 3
           when nota = 4  then 4
           else 5
         end as lista
  from cobertura co
),
decisao as (
  select i.*,
         case
           when lista = 5 then
             case when fisico_90d = 0 then false
                  else coalesce(dias_consumo_geral, 0) <= par.dias_cobertura_geral end
           when lista in (3, 4) then   -- F1 × peso + F2
             coalesce(dias_consumo_geral, 0) <= par.dias_cobertura_geral
           else                        -- listas 1 e 2: F2; controlado também precisa de F1×peso+F2 abaixo do limite geral
             coalesce(dias_consumo_filial2, 0) <= par.dias_cobertura_filial2
             and (controlado = 0 or coalesce(dias_consumo_geral, 0) < par.dias_cobertura_geral)
         end as comprar,
         -- = media_consumo_diario * dias_compra, sem a divisão intermediária (200/120*30 dava 50,0...01)
         (fisico_30d + fisico_90d) * par.dias_compra / 120.0 as necessidade
  from indicacao i cross join par
)
select d.cdpro, d.descr, d.situa, d.unida, d.controlado,
       d.estoque_filial1, d.estoque_filial2,
       d.fisico_30d, d.fisico_90d, d.custo_90d, d.frequencia_90d,
       d.prcom, d.prcomn,
       substr('CBA', d.nota_financeiro, 1) as curva_financeiro,
       substr('CBA', d.nota_fisico, 1)     as curva_fisico,
       substr('CBA', d.nota_frequencia, 1) as curva_frequencia,
       d.nota, d.lista,
       round(d.media_consumo_diario, 4) as media_consumo_diario,
       round(d.dias_consumo_geral, 1)   as dias_consumo_geral,
       round(d.dias_consumo_filial2, 1) as dias_consumo_filial2,
       d.comprar,
       coalesce(q.quantidade, 0)            as quantidade_compra,
       d.prcomn * coalesce(q.quantidade, 0) as total_compra,
       round(d.dias_consumo_filial1, 1) as dias_consumo_filial1
from decisao d
cross join par
left join lateral (
  select min(x) as quantidade
  from unnest(par.embalagens) x
  where d.comprar and d.necessidade > 0 and x >= d.necessidade
) q on true;

create or replace function public.compras_negociacao(p_ciclo integer default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.compras_ciclo;
begin
  perform public.compras_exige(array['admin', 'comprador']);
  select * into c from public.compras_ciclo
  where id = coalesce(p_ciclo, (select id from public.compras_ciclo where status <> 'montagem' order by (status = 'aberto') desc, id desc limit 1));
  if c.id is null then return jsonb_build_object('ciclo', null, 'itens', '[]'::jsonb, 'fornecedores', '[]'::jsonb); end if;
  return (
    with it as (
      select i.cdpro, d.descr, d.unida, i.cdpro < 0 avulso, l.lista, q.quantidade,
             coalesce(nullif(p.prcomn, 0), p.prcom) preco_ref, pf.cdfnr habitual
      from public.compras_ciclo_item i
      cross join lateral public.compras_item_descr(i.cdpro, c.id) d
      join public.compras_ciclo_qtd(c.id) q on q.cdpro = i.cdpro
      left join public.compras_produto p on p.cdpro = i.cdpro
      left join public.compras_lista l on l.cdpro = i.cdpro
      left join public.compras_produto_fornecedor pf on pf.cdpro = i.cdpro
      where i.ciclo_id = c.id and i.retirado_em is null
    ), cot as (
      select k.cdpro, k.cnpj, coalesce(f.fantasia, f.razao, k.cnpj) fornecedor, k.preco, k.qtd_min, k.lances, k.cego, k.atualizado_em,
             k.preco * greatest(it.quantidade, coalesce(k.qtd_min, 0)) total,
             row_number() over (partition by k.cdpro order by k.preco, k.atualizado_em) pos
      from public.compras_cotacao k join it on it.cdpro = k.cdpro
      left join public.compras_fornecedor f on f.cnpj = k.cnpj
      where k.ciclo_id = c.id and k.preco is not null
    ), item as (
      select it.*, (select count(*) from cot where cot.cdpro = it.cdpro) n_cot,
             (select row_to_json(x) from (select cnpj, fornecedor, preco, total, qtd_min from cot where cot.cdpro = it.cdpro and pos = 1) x) menor,
             (select preco from cot where cot.cdpro = it.cdpro and pos = 2) segundo,
             coalesce((select jsonb_agg(jsonb_build_object('cnpj', cnpj, 'fornecedor', fornecedor, 'preco', preco, 'qtd_min', qtd_min, 'lances', lances,
                                                           'reduziu', cego, 'total', total, 'atualizado_em', atualizado_em, 'pos', pos) order by pos)
                       from cot where cot.cdpro = it.cdpro), '[]'::jsonb) cotacoes
      from it
    )
    select jsonb_build_object(
      'ciclo', jsonb_build_object('id', c.id, 'status', c.status, 'aberto_em', c.aberto_em, 'fecha_em', c.fecha_em, 'travado_em', c.travado_em,
                                  'fechado_para_fornecedor', c.fecha_em is not null and c.fecha_em <= now()),
      'ciclos', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'status', status) order by id desc), '[]') from public.compras_ciclo where status <> 'montagem'),
      'itens', coalesce((select jsonb_agg(jsonb_build_object(
          'cdpro', cdpro, 'descr', descr, 'unida', unida, 'avulso', avulso, 'lista', lista, 'quantidade', quantidade,
          'preco_ref', preco_ref, 'total_ref', preco_ref * quantidade, 'n_cot', n_cot, 'menor', menor, 'segundo', segundo,
          'cotacoes', cotacoes) order by (menor is null), descr) from item), '[]'::jsonb),
      'fornecedores', coalesce((select jsonb_agg(x order by (x ->> 'total_menor')::numeric desc nulls last) from (
          select jsonb_build_object('cnpj', cnpj, 'fornecedor', min(fornecedor), 'itens_cotados', count(*),
                                    'itens_menor', count(*) filter (where pos = 1),
                                    'total_menor', coalesce(sum(total) filter (where pos = 1), 0),
                                    'ultima', max(atualizado_em)) x
          from cot group by cnpj) s), '[]'::jsonb)));
end $$;

revoke all on function public.compras_negociacao(integer) from public, anon, authenticated;
grant execute on function public.compras_negociacao(integer) to authenticated;
