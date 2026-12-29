-- Por fornecedor, versão por PRAZO (o norte): compra o que falta para cobrir p_dias de estoque.
--  * Estoque = F1 x peso + F2 + pedidos fechados no portal ainda não recebidos (60 dias).
--  * Itens: histórico de compras do GRUPO do fornecedor (mesma raiz de CNPJ, 8 dígitos)
--           + itens sem nenhum preço em ciclos abertos/travados de outros fornecedores
--           + (p_outros) qualquer item ativo que não cobre o prazo, mesmo nunca comprado deste fornecedor.
--  * p_valor (opcional) vira teto: o valor é distribuído priorizando quem tem menos dias
--    (listas 1 e 2 pesam 1,5x), sem passar do prazo em nenhum item.
create or replace function public.compras_pedido_fornecedor_prazo(p_cnpj text, p_dias integer default 180, p_base integer default 90,
                                                                  p_valor numeric default null, p_outros boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_cnpj text := regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g'); r jsonb; raiz text;
begin
  perform public.compras_exige(array['admin', 'comprador']);
  if p_base not in (90, 180) then raise exception 'Base de consumo deve ser 90 ou 180 dias' using errcode = '22023'; end if;
  if p_dias is null or p_dias < 7 or p_dias > 730 then raise exception 'Prazo de cobertura entre 7 e 730 dias' using errcode = '22023'; end if;
  if p_valor is not null and p_valor <= 0 then p_valor := null; end if;
  if length(v_cnpj) <> 14 then raise exception 'Escolha o fornecedor' using errcode = '22023'; end if;
  raiz := left(v_cnpj, 8);

  with par as (select * from public.compras_parametro where id),
  grupo as (select cnpj from public.compras_fornecedor where left(cnpj, 8) = raiz union select v_cnpj),
  hist as (
    select cdpro, max(ultima_entrada) ultima, sum(lotes)::int lotes from public.compras_fornecedor_item
    where cdfnr in (select cnpj from grupo) group by cdpro
  ),
  sem_cot as (
    select i.cdpro, string_agg(distinct 'ciclo ' || i.ciclo_id || coalesce(' (' || (select string_agg(coalesce(f.fantasia, s), ', ') from unnest(c.so_cnpj) s left join public.compras_fornecedor f on f.cnpj = s) || ')', ''), ', ') ciclos
    from public.compras_ciclo_item i join public.compras_ciclo c on c.id = i.ciclo_id
    where c.status in ('aberto', 'travado') and i.retirado_em is null and i.cdpro > 0
      and not (coalesce(c.so_cnpj, '{}') && array(select cnpj from grupo))
      and not exists (select 1 from public.compras_cotacao k where k.ciclo_id = i.ciclo_id and k.cdpro = i.cdpro and k.preco is not null)
    group by i.cdpro
  ),
  transito as (
    select (x ->> 'cdpro')::int cdpro, sum((x ->> 'quantidade')::numeric) qtd,
           string_agg(format('%s %s pedido a %s em %s (ciclo %s)', public.compras_num_br((x ->> 'quantidade')::numeric, null), coalesce(x ->> 'unida', ''),
                             coalesce(f.fantasia, f.razao, pd.cnpj), to_char(pd.fechado_em at time zone 'America/Sao_Paulo', 'DD/MM'), pd.ciclo_id), '; ' order by pd.fechado_em) txt
    from public.compras_ciclo_pedido pd cross join jsonb_array_elements(pd.itens) x
    left join public.compras_fornecedor f on f.cnpj = pd.cnpj
    where pd.fechado_em > now() - interval '60 days'
      and not exists (select 1 from public.compras_fornecedor_item fi
                       where fi.cdfnr = pd.cnpj and fi.cdpro = (x ->> 'cdpro')::int
                         and fi.ultima_entrada >= (pd.fechado_em at time zone 'America/Sao_Paulo')::date)
    group by 1
  ),
  universo as (
    select cdpro from hist union select cdpro from sem_cot
    union select p.cdpro from public.compras_produto p where p_outros and p.situa = 'A'
  ),
  base as (
    select u.cdpro, p.descr, p.unida, p.grupo, p.situa, l.lista, h.cdpro is not null as do_fornecedor, sc.ciclos as sem_cotacao,
           h.ultima as ultima_entrada, h.lotes,
           coalesce(nullif(p.prcomn, 0), nullif(p.prcom, 0)) as preco,
           coalesce(e.estoque_filial1, 0) as e1, coalesce(e.estoque_filial2, 0) as e2,
           coalesce(t.qtd, 0) as transito, t.txt as transito_txt,
           greatest(coalesce(e.estoque_filial1, 0) * par.peso_estoque_filial1 + coalesce(e.estoque_filial2, 0), 0) + coalesce(t.qtd, 0) as s,
           case when l.lista in (1, 2) then 1.5 else 1 end as w,
           case when p_base = 90 then coalesce(k."ConsolidadoFisico90D", 0) / 90.0 else coalesce(k180.fisico_180d, 0) / 180.0 end as c
    from universo u cross join par
    join public.compras_produto p on p.cdpro = u.cdpro
    left join hist h on h.cdpro = u.cdpro
    left join sem_cot sc on sc.cdpro = u.cdpro
    left join public.compras_estoque e on e.cdpro = u.cdpro
    left join public."DataSet_Compras_12110_18100" k on k."CDPRO" = u.cdpro
    left join public.compras_consumo180 k180 on k180.cdpro = u.cdpro
    left join public.compras_lista l on l.cdpro = u.cdpro
    left join transito t on t.cdpro = u.cdpro
  ),
  calc as (
    select b.*, case when b.c > 0 and b.preco > 0 then b.s / b.c end as cov,
           case when b.c > 0 and b.preco > 0 then b.s / (b.c * b.w) end as covw,
           case when b.c > 0 and b.preco > 0 then b.preco * b.c * b.w end as a,
           case when b.c > 0 and b.preco > 0 then greatest(b.c * p_dias - b.s, 0) * b.preco end as custo_prazo
    from base b
    where b.do_fornecedor or b.sem_cotacao is not null or (b.c > 0 and b.s < b.c * p_dias)   -- "outros" só se não cobrem o prazo
  ),
  ordem as (
    select covw, a, row_number() over w as k, sum(a) over w as sa, sum(a * covw) over w as sac, lead(covw) over w as prox
    from calc where a > 0 window w as (order by covw, cdpro)
  ),
  nivel as (
    select case when p_valor is null or p_valor >= (select coalesce(sum(custo_prazo), 0) from calc) then null
                else (select (p_valor + sac) / sa from ordem where prox is null or prox * sa - sac >= p_valor order by k limit 1) end as d
  ),
  item as (
    select calc.*, case when nivel.d is null then p_dias else least(nivel.d * w, p_dias) end as alvo
    from calc cross join nivel
  ),
  item2 as (
    select item.*, case when a > 0 and alvo * c > s then
             greatest(round((alvo * c - s) / public.compras_passo(alvo * c - s)) * public.compras_passo(alvo * c - s), 0) else 0 end as q
    from item
  )
  select jsonb_build_object(
    'cnpj', v_cnpj, 'fornecedor', (select coalesce(fantasia, razao, v_cnpj) from public.compras_fornecedor where cnpj = v_cnpj),
    'grupo', (select jsonb_agg(jsonb_build_object('cnpj', g.cnpj, 'nome', coalesce(f.fantasia, f.razao, g.cnpj))) from grupo g left join public.compras_fornecedor f on f.cnpj = g.cnpj),
    'dias', p_dias, 'valor', p_valor, 'base', p_base, 'outros', p_outros, 'peso_f1', (select peso_estoque_filial1 from par),
    'custo_prazo', (select round(coalesce(sum(custo_prazo), 0), 2) from calc),
    'dias_alvo', coalesce((select round(least(d, p_dias), 1) from nivel), p_dias),
    'limitado_valor', (select d is not null from nivel),
    'total', coalesce(sum(round(q * coalesce(preco, 0), 2)), 0),
    'itens', coalesce(jsonb_agg(jsonb_build_object(
      'cdpro', cdpro, 'descr', descr, 'unida', unida, 'grupo', grupo, 'situa', situa, 'lista', lista,
      'habitual', do_fornecedor, 'origem', case when do_fornecedor then 'fornecedor' when sem_cotacao is not null then 'sem_cotacao' else 'outros' end,
      'sem_cotacao', sem_cotacao, 'ultima', ultima_entrada, 'lotes', lotes,
      'preco', preco, 'e1', e1, 'e2', e2, 'transito', transito, 'transito_txt', transito_txt,
      'consumo_dia', round(c, 4), 'consumo_base', round(c * p_base, 2),
      'dias_atual', round(cov, 1), 'qtd', q, 'total', round(q * coalesce(preco, 0), 2),
      'dias_apos', case when c > 0 then round((s + q) / c, 1) end,
      'motivo', case when coalesce(preco, 0) <= 0 then 'sem preço' when c <= 0 then 'sem consumo'
                     when q = 0 and transito > 0 then 'já pedido (a caminho)'
                     when q = 0 then 'estoque cobre o prazo' end)
      order by q * coalesce(preco, 0) desc, cov nulls last, descr), '[]'::jsonb))
  into r from item2;
  return r;
end $$;
revoke all on function public.compras_pedido_fornecedor_prazo(text, integer, integer, numeric, boolean) from public, anon;
grant execute on function public.compras_pedido_fornecedor_prazo(text, integer, integer, numeric, boolean) to authenticated;

-- Ciclo exclusivo vale para o GRUPO (todas as filiais/CNPJs com a mesma raiz) e convida os acessos de todas.
do $$
declare d text;
  s1 text := $s$values ('aberto', a.email, now(), a.email, p_fecha_em, array[p_cnpj]) returning id into cid;$s$;
  s2 text := $s$from public.compras_acesso where papel = 'fornecedor' and ativo and cdfnr = p_cnpj;$s$;
begin
  d := pg_get_functiondef('public.compras_ciclo_fornecedor(text,jsonb,timestamptz)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em compras_ciclo_fornecedor'; end if;
  d := replace(d, s1, $r$values ('aberto', a.email, now(), a.email, p_fecha_em,
          array(select distinct x from (select cnpj x from public.compras_fornecedor where left(cnpj, 8) = left(p_cnpj, 8) union select p_cnpj) g order by x))
  returning id into cid;$r$);
  d := replace(d, s2, $r$from public.compras_acesso where papel = 'fornecedor' and ativo and left(cdfnr, 8) = left(p_cnpj, 8);$r$);
  execute d;
end $$;
