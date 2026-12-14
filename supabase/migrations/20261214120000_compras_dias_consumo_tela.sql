-- DiasConsumo da tela decide a lista (Ricardo, 14/12/2026): um limite único para todas as listas,
-- padrão 45 dias; listas 1 e 2 medem pela F2, listas 3 a 5 por F1 × peso + F2. Ao mudar o limite na tela,
-- itens, quantidades e valor se recalculam. Para isso:
--  * compras_lista ganha quantidade_sugerida (embalagem para dias_compra de consumo, para qualquer item com consumo);
--  * compras_lista_compacta devolve essa quantidade (coluna qs);
--  * compras_qtd_pedido usa a sugerida quando o item não entra pela regra padrão (ex.: entrou por um limite maior);
--  * o limite padrão das listas 1 e 2 passa de 30 para 45 dias (mesmo valor das listas 3 a 5).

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
       round(d.dias_consumo_filial1, 1) as dias_consumo_filial1,
       coalesce(qs.quantidade, 0)           as quantidade_sugerida
from decisao d
cross join par
left join lateral (
  select min(x) as quantidade
  from unnest(par.embalagens) x
  where d.comprar and d.necessidade > 0 and x >= d.necessidade
) q on true
left join lateral (
  -- sugestão para qualquer item com consumo (a tela decide quem entra pela faixa de DiasConsumo)
  select min(x) as quantidade
  from unnest(par.embalagens) x
  where d.necessidade > 0 and x >= d.necessidade
) qs on true;

create or replace function public.compras_lista_compacta()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare a public.compras_acesso; vp boolean;
begin
  a := public.compras_exige(array['admin', 'comprador', 'producao']);
  vp := a.papel <> 'producao';
  return jsonb_build_object(
    'atualizado_em', (select max(synced_at) from public.compras_estoque),
    'colunas', jsonb_build_array('cdpro', 'descr', 'situa', 'unida', 'ctrl', 'e1', 'e2', 'f30', 'f90',
                                 'cf', 'cfi', 'cfr', 'lista', 'media', 'dg', 'd2', 'comprar', 'qtd', 'qtdF',
                                 'ajustado', 'prcomn', 'cdfnr', 'forn', 'd1', 'inativo', 'qs'),
    'linhas', coalesce((
      select jsonb_agg(jsonb_build_array(
               l.cdpro, l.descr, l.situa, l.unida, l.controlado, l.estoque_filial1, l.estoque_filial2,
               l.fisico_30d, l.fisico_90d, l.curva_financeiro, l.curva_fisico, l.curva_frequencia, l.lista,
               l.media_consumo_diario, l.dias_consumo_geral, l.dias_consumo_filial2, l.comprar,
               l.quantidade_compra, coalesce(aj.quantidade, l.quantidade_compra), aj.cdpro is not null,
               case when vp then l.prcomn end,
               case when vp then pf.cdfnr end,
               case when vp then coalesce(cf.fantasia, cf.razao, pf.cdfnr) end,
               l.dias_consumo_filial1, ina.cdpro is not null, l.quantidade_sugerida))
      from public.compras_lista l
      left join public.compras_pedido_ajuste aj on aj.cdpro = l.cdpro
      left join public.compras_produto_fornecedor pf on pf.cdpro = l.cdpro
      left join public.compras_fornecedor cf on cf.cnpj = pf.cdfnr
      left join public.compras_pedido_inativo ina on ina.cdpro = l.cdpro), '[]'::jsonb));
end $function$;

create or replace function public.compras_qtd_pedido()
returns table (cdpro integer, quantidade numeric) language sql stable security definer set search_path to 'public' as $function$
  select l.cdpro, coalesce(aj.quantidade, nullif(l.quantidade_compra, 0), l.quantidade_sugerida, 0)
  from public.compras_lista l left join public.compras_pedido_ajuste aj on aj.cdpro = l.cdpro;
$function$;

update public.compras_parametro set dias_cobertura_filial2 = 45, atualizado_em = now(), atualizado_por = 'ricardo@atendimentomedicinal.net'
where id and dias_cobertura_filial2 <> 45;
