-- CONSULTA (apoio ao comprador): produtos por fornecedor ou por busca, com histórico de entradas do FórmulaCerta
-- (lotes recebidos nos últimos 3 anos), cotações no portal, estoque, consumo e preço de referência.
create or replace function public.compras_consulta(p_cnpj text default null, p_q text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare q text := nullif(btrim(coalesce(p_q, '')), ''); cn text := nullif(btrim(coalesce(p_cnpj, '')), '');
        cic integer := (select id from public.compras_ciclo where status in ('aberto', 'travado') order by (status = 'aberto') desc, fecha_em, id desc limit 1);
begin
  perform public.compras_exige(array['admin', 'comprador']);
  if cn is null and (q is null or length(q) < 2) then
    raise exception 'Escolha um fornecedor ou digite pelo menos 2 letras do produto' using errcode = '22023';
  end if;
  return coalesce((
    with base as (
      select p.cdpro from public.compras_produto p
       where (q is null or p.cdpro::text = q or p.descr ilike '%' || q || '%')
         and (cn is null or exists (select 1 from public.compras_fornecedor_item fi where fi.cdpro = p.cdpro and fi.cdfnr = cn)
                         or exists (select 1 from public.compras_cotacao k where k.cdpro = p.cdpro and k.cnpj = cn and k.preco is not null))
    ), lin as (
      select p.cdpro, p.descr, p.unida, p.situa, coalesce(nullif(p.prcomn, 0), p.prcom) preco_ref,
             l.lista, l.fisico_90d consumo_90d, coalesce(l.estoque_filial1, 0) + coalesce(l.estoque_filial2, 0) estoque,
             coalesce(hf.fantasia, hf.razao, pf.cdfnr) habitual,
             fi.lotes, fi.ultima_entrada,
             (select count(*) from public.compras_cotacao k where k.cdpro = p.cdpro and k.preco is not null and (cn is null or k.cnpj = cn)) cotacoes,
             (select jsonb_build_object('preco', k.preco, 'em', k.atualizado_em, 'ciclo', k.ciclo_id,
                                        'fornecedor', coalesce(f.fantasia, f.razao, k.cnpj))
                from public.compras_cotacao k left join public.compras_fornecedor f on f.cnpj = k.cnpj
               where k.cdpro = p.cdpro and k.preco is not null and (cn is null or k.cnpj = cn)
               order by k.atualizado_em desc limit 1) ultima_cot,
             (select string_agg(y.nome || ' (' || y.lotes || ')', ', ' order by y.lotes desc, y.ult desc)
                from (select coalesce(f.fantasia, f.razao, x.cdfnr) nome, sum(x.lotes) lotes, max(x.ultima_entrada) ult
                        from public.compras_fornecedor_item x left join public.compras_fornecedor f on f.cnpj = x.cdfnr
                       where x.cdpro = p.cdpro group by 1 order by 2 desc, 3 desc limit 4) y) fornecedores,
             exists (select 1 from public.compras_ciclo_item i where i.ciclo_id = cic and i.cdpro = p.cdpro and i.retirado_em is null) no_ciclo
        from base b join public.compras_produto p on p.cdpro = b.cdpro
        left join public.compras_lista l on l.cdpro = p.cdpro
        left join public.compras_produto_fornecedor pf on pf.cdpro = p.cdpro
        left join public.compras_fornecedor hf on hf.cnpj = pf.cdfnr
        left join public.compras_fornecedor_item fi on fi.cdpro = p.cdpro and fi.cdfnr = cn
    )
    select jsonb_agg(to_jsonb(lin) order by coalesce(lin.lotes, 0) desc, lin.cotacoes desc, lin.descr)
      from (select * from lin order by coalesce(lotes, 0) desc, cotacoes desc, descr limit 500) lin), '[]'::jsonb);
end $$;
revoke all on function public.compras_consulta(text, text) from public, anon;
grant execute on function public.compras_consulta(text, text) to authenticated;
