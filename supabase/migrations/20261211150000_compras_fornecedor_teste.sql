-- Fornecedor de teste (CNPJ fictício, fora do FórmulaCerta): o nome vem do acesso quando o CNPJ não está em compras_fornecedor.
-- Acesso de teste: ricardo.medicinal@gmail.com como FORNECEDOR TESTE (99.999.999/0001-91), pedido pelo Ricardo em 11/12/2026.

create or replace function public.compras_nome_fornecedor(p_cnpj text)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select coalesce(f.fantasia, f.razao) from public.compras_fornecedor f where f.cnpj = p_cnpj),
                  (select a.nome from public.compras_acesso a where a.papel = 'fornecedor' and a.cdfnr = p_cnpj and a.nome is not null order by a.email limit 1),
                  p_cnpj);
$$;
revoke all on function public.compras_nome_fornecedor(text) from public, anon, authenticated;

create or replace function public.compras_eu()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('email', a.email, 'papel', a.papel, 'nome', a.nome, 'cnpj', a.cdfnr,
                            'fornecedor', case when a.cdfnr is not null then public.compras_nome_fornecedor(a.cdfnr) end)
  from public.compras_meu_acesso() a where a.email is not null;
$$;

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
      select k.cdpro, k.cnpj, coalesce(f.fantasia, f.razao, public.compras_nome_fornecedor(k.cnpj)) fornecedor, k.preco, k.qtd_min, k.lances, k.cego, k.atualizado_em,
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

insert into public.compras_acesso (email, nome, papel, cdfnr, ativo, criado_por)
values ('ricardo.medicinal@gmail.com', 'FORNECEDOR TESTE', 'fornecedor', '99999999000191', true, 'ricardo@atendimentomedicinal.net')
on conflict (email) do update set nome = excluded.nome, papel = excluded.papel, cdfnr = excluded.cdfnr, ativo = true;
insert into public.compras_acesso_hist (alterado_por, antes, depois)
select 'ricardo@atendimentomedicinal.net', null, to_jsonb(a) from public.compras_acesso a where a.email = 'ricardo.medicinal@gmail.com';
