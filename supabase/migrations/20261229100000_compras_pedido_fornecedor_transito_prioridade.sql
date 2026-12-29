-- Por fornecedor: (1) desconta o que está em pedido fechado do portal (60 dias) e ainda não entrou no ERP;
-- (2) listas 1 e 2 têm prioridade: miram 1,5x os dias de cobertura dos demais itens (e entram primeiro quando em falta).
create or replace function public.compras_pedido_fornecedor(p_cnpj text, p_valor numeric, p_base integer default 90)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_cnpj text := regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g'); r jsonb;
begin
  perform public.compras_exige(array['admin', 'comprador']);
  if p_base not in (90, 180) then raise exception 'Base de consumo deve ser 90 ou 180 dias' using errcode = '22023'; end if;
  if p_valor is null or p_valor <= 0 then raise exception 'Informe o valor do pedido' using errcode = '22023'; end if;

  with par as (select * from public.compras_parametro where id),
  transito as (
    select (x ->> 'cdpro')::int cdpro, sum((x ->> 'quantidade')::numeric) qtd,
           string_agg(format('%s %s pedido a %s em %s (ciclo %s)', public.compras_num_br((x ->> 'quantidade')::numeric, null), coalesce(x ->> 'unida', ''),
                             coalesce(f.fantasia, f.razao, pd.cnpj), to_char(pd.fechado_em at time zone 'America/Sao_Paulo', 'DD/MM'), pd.ciclo_id), '; ' order by pd.fechado_em) txt
    from public.compras_ciclo_pedido pd
    cross join jsonb_array_elements(pd.itens) x
    left join public.compras_fornecedor f on f.cnpj = pd.cnpj
    where pd.fechado_em > now() - interval '60 days'
      and not exists (select 1 from public.compras_fornecedor_item fi
                       where fi.cdfnr = pd.cnpj and fi.cdpro = (x ->> 'cdpro')::int
                         and fi.ultima_entrada >= (pd.fechado_em at time zone 'America/Sao_Paulo')::date)
    group by 1
  ),
  base as (
    select i.cdpro, p.descr, p.unida, p.grupo, p.situa, l.lista, pf.cdfnr = v_cnpj as habitual, i.ultima_entrada, i.lotes,
           coalesce(nullif(p.prcomn, 0), nullif(p.prcom, 0)) as preco,
           coalesce(e.estoque_filial1, 0) as e1, coalesce(e.estoque_filial2, 0) as e2,
           coalesce(t.qtd, 0) as transito, t.txt as transito_txt,
           greatest(coalesce(e.estoque_filial1, 0) * par.peso_estoque_filial1 + coalesce(e.estoque_filial2, 0), 0) + coalesce(t.qtd, 0) as s,
           case when l.lista in (1, 2) then 1.5 else 1 end as w,
           case when p_base = 90 then coalesce(k."ConsolidadoFisico90D", 0) / 90.0
                else coalesce(k180.fisico_180d, 0) / 180.0 end as c
    from public.compras_fornecedor_item i
    cross join par
    join public.compras_produto p on p.cdpro = i.cdpro
    left join public.compras_estoque e on e.cdpro = i.cdpro
    left join public."DataSet_Compras_12110_18100" k on k."CDPRO" = i.cdpro
    left join public.compras_consumo180 k180 on k180.cdpro = i.cdpro
    left join public.compras_produto_fornecedor pf on pf.cdpro = i.cdpro
    left join public.compras_lista l on l.cdpro = i.cdpro
    left join transito t on t.cdpro = i.cdpro
    where i.cdfnr = v_cnpj
  ),
  calc as (
    -- cw = consumo ponderado: lista 1 e 2 "consomem" 1,5x na hora de dividir a verba
    select b.*, b.c * b.w as cw,
           case when b.c > 0 and b.preco > 0 then b.s / b.c end as cov,
           case when b.c > 0 and b.preco > 0 then b.s / (b.c * b.w) end as covw,
           case when b.c > 0 and b.preco > 0 then b.preco * b.c * b.w end as a
    from base b
  ),
  ordem as (
    select covw, a, row_number() over w as k, sum(a) over w as sa, sum(a * covw) over w as sac,
           lead(covw) over w as prox
    from calc where a > 0
    window w as (order by covw, cdpro)
  ),
  nivel as (
    select (p_valor + sac) / sa as d from ordem
    where prox is null or prox * sa - sac >= p_valor
    order by k limit 1
  ),
  item as (
    select calc.*, nivel.d,
           case when a > 0 and nivel.d > covw then
             greatest(round(cw * (nivel.d - covw) / public.compras_passo(cw * (nivel.d - covw))) * public.compras_passo(cw * (nivel.d - covw)), 0)
           else 0 end as q
    from calc left join nivel on true
  )
  select jsonb_build_object(
    'cnpj', v_cnpj, 'fornecedor', (select coalesce(fantasia, razao, v_cnpj) from public.compras_fornecedor where cnpj = v_cnpj),
    'valor', p_valor, 'base', p_base, 'peso_f1', (select peso_estoque_filial1 from par),
    'dias_alvo', (select round(d, 1) from nivel), 'dias_alvo_l12', (select round(d * 1.5, 1) from nivel),
    'total', coalesce(sum(round(q * coalesce(preco, 0), 2)), 0),
    'itens', coalesce(jsonb_agg(jsonb_build_object(
      'cdpro', cdpro, 'descr', descr, 'unida', unida, 'grupo', grupo, 'situa', situa, 'lista', lista,
      'habitual', habitual, 'ultima', ultima_entrada, 'lotes', lotes,
      'preco', preco, 'e1', e1, 'e2', e2, 'transito', transito, 'transito_txt', transito_txt,
      'consumo_dia', round(c, 4), 'consumo_base', round(c * p_base, 2),
      'dias_atual', round(cov, 1), 'qtd', q, 'total', round(q * coalesce(preco, 0), 2),
      'dias_apos', case when c > 0 then round((s + q) / c, 1) end,
      'motivo', case when coalesce(preco, 0) <= 0 then 'sem preço' when c <= 0 then 'sem consumo'
                     when q = 0 and transito > 0 then 'já pedido (a caminho)'
                     when q = 0 then 'estoque acima do alvo' end)
      order by q * coalesce(preco, 0) desc, cov nulls last, descr), '[]'::jsonb))
  into r from item;
  return r;
end $$;
