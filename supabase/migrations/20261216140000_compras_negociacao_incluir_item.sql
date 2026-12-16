-- Inclusão de itens na Negociação (ciclo aberto ou travado), com ou sem código, apontando o fornecedor
-- (cnpj_alvo = CNPJ) ou todos (cnpj_alvo = ''). O preço desses itens é lançado pelo comprador na aba do fornecedor.
alter table public.compras_ciclo_item add column if not exists cnpj_alvo text;
comment on column public.compras_ciclo_item.cnpj_alvo is 'Item incluído na Negociação: CNPJ do fornecedor apontado, '''' = todos. Null = item normal do ciclo.';

create or replace function public.compras_negociacao_incluir(p_ciclo integer, p_cdpro integer, p_descr text, p_unida text,
                                                            p_quantidade numeric, p_cnpj text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo; cd integer; alvo text := coalesce(btrim(p_cnpj), '');
begin
  a := public.compras_exige(array['admin', 'comprador']);
  select * into c from public.compras_ciclo where id = p_ciclo and status in ('aberto', 'travado');
  if c.id is null then raise exception 'O ciclo % não está em negociação', p_ciclo using errcode = '22023'; end if;
  if p_cnpj is null then raise exception 'Aponte o fornecedor (ou todos)' using errcode = '22023'; end if;
  if alvo <> '' and not exists (select 1 from public.compras_fornecedor where cnpj = alvo) then
    raise exception 'Fornecedor % não encontrado', alvo using errcode = '22023';
  end if;
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Informe a quantidade' using errcode = '22023'; end if;
  if p_cdpro is not null then
    if not exists (select 1 from public.compras_produto where cdpro = p_cdpro) then
      raise exception 'Produto % não está no cadastro', p_cdpro using errcode = '22023';
    end if;
    cd := p_cdpro;
    if exists (select 1 from public.compras_ciclo_item where ciclo_id = c.id and cdpro = cd and retirado_em is null and cnpj_alvo is null) then
      raise exception 'Este produto já está no ciclo %', c.id using errcode = '22023';
    end if;
    insert into public.compras_ciclo_item (ciclo_id, cdpro, incluido_por, quantidade, manual, apos_abertura, cnpj_alvo)
    values (c.id, cd, a.email, p_quantidade, true, true, alvo)
    on conflict (ciclo_id, cdpro) do update set quantidade = excluded.quantidade, manual = true, apos_abertura = true,
      cnpj_alvo = excluded.cnpj_alvo, retirado_em = null, retirado_por = null, qtd_travada = null,
      incluido_por = excluded.incluido_por, incluido_em = now();
  else
    if coalesce(btrim(p_descr), '') = '' then raise exception 'Informe a descrição do item' using errcode = '22023'; end if;
    cd := -nextval('public.compras_avulso_seq')::integer;
    insert into public.compras_ciclo_item (ciclo_id, cdpro, incluido_por, quantidade, descr_avulsa, unida_avulsa, manual, apos_abertura, cnpj_alvo)
    values (c.id, cd, a.email, p_quantidade, upper(btrim(p_descr)), nullif(upper(btrim(coalesce(p_unida, ''))), ''), true, true, alvo);
  end if;
  return jsonb_build_object('ciclo', c.id, 'cdpro', cd, 'cnpj', alvo);
end $$;
revoke all on function public.compras_negociacao_incluir(integer, integer, text, text, numeric, text) from public, anon;
grant execute on function public.compras_negociacao_incluir(integer, integer, text, text, numeric, text) to authenticated;

-- Preço lançado pelo comprador para um item incluído na Negociação (p_preco nulo = apaga o preço)
create or replace function public.compras_negociacao_preco(p_ciclo integer, p_cdpro integer, p_cnpj text, p_preco numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; i public.compras_ciclo_item;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if not exists (select 1 from public.compras_ciclo where id = p_ciclo and status in ('aberto', 'travado')) then
    raise exception 'O ciclo % não está em negociação', p_ciclo using errcode = '22023';
  end if;
  select * into i from public.compras_ciclo_item where ciclo_id = p_ciclo and cdpro = p_cdpro and retirado_em is null;
  if i.cdpro is null or i.cnpj_alvo is null then
    raise exception 'Só itens incluídos na Negociação aceitam preço do comprador' using errcode = '22023';
  end if;
  if i.cnpj_alvo <> '' and i.cnpj_alvo <> p_cnpj then
    raise exception 'Este item foi apontado para outro fornecedor' using errcode = '22023';
  end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo
             and itens @> jsonb_build_array(jsonb_build_object('cdpro', p_cdpro))) then
    raise exception 'Este item está num pedido já fechado. Reabra o pedido do fornecedor antes.' using errcode = '22023';
  end if;
  if p_preco is null then
    delete from public.compras_cotacao where ciclo_id = p_ciclo and cdpro = p_cdpro and cnpj = p_cnpj;
  else
    if p_preco <= 0 then raise exception 'Informe um preço maior que zero' using errcode = '22023'; end if;
    insert into public.compras_cotacao (ciclo_id, cdpro, cnpj, preco, lances, atualizado_por, primeiro_preco_em, confirmado_em)
    values (p_ciclo, p_cdpro, p_cnpj, p_preco, 1, a.email, now(), now())
    on conflict (ciclo_id, cdpro, cnpj) do update set preco = excluded.preco, atualizado_em = now(),
      atualizado_por = excluded.atualizado_por, confirmado_em = now();
  end if;
  insert into public.compras_cotacao_hist (ciclo_id, cdpro, cnpj, preco, qtd_min, validade, feito_por)
  values (p_ciclo, p_cdpro, p_cnpj, p_preco, null, null, a.email);
  return jsonb_build_object('cdpro', p_cdpro, 'cnpj', p_cnpj, 'preco', p_preco);
end $$;
revoke all on function public.compras_negociacao_preco(integer, integer, text, numeric) from public, anon;
grant execute on function public.compras_negociacao_preco(integer, integer, text, numeric) to authenticated;

-- Negociação: devolve cnpj_alvo e cria a aba do fornecedor apontado mesmo sem preço ainda
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  velho := $v$             l.fisico_90d consumo_90d,$v$;
  if position(velho in d) = 0 then raise exception 'compras_negociacao: it não encontrado'; end if;
  d := replace(d, velho, $v$             i.cnpj_alvo, l.fisico_90d consumo_90d,$v$);
  velho := $v$'consumo_90d', consumo_90d, 'estoque', estoque)$v$;
  if position(velho in d) = 0 then raise exception 'compras_negociacao: json do item não encontrado'; end if;
  d := replace(d, velho, $v$'consumo_90d', consumo_90d, 'estoque', estoque, 'cnpj_alvo', cnpj_alvo)$v$);
  velho := $v$          from cot left join esc on esc.cdpro = cot.cdpro and esc.cnpj = cot.cnpj
          group by cot.cnpj) s)$v$;
  if position(velho in d) = 0 then raise exception 'compras_negociacao: fornecedores não encontrado'; end if;
  d := replace(d, velho, $v$          from cot left join esc on esc.cdpro = cot.cdpro and esc.cnpj = cot.cnpj
          group by cot.cnpj
          union all
          select jsonb_build_object('cnpj', g.cnpj_alvo, 'fornecedor', coalesce(f.fantasia, f.razao, public.compras_nome_fornecedor(g.cnpj_alvo)),
                                    'itens_cotados', 0, 'itens_menor', 0, 'itens', 0, 'total', 0, 'ultima', null)
          from (select distinct cnpj_alvo from public.compras_ciclo_item
                 where ciclo_id = c.id and retirado_em is null and coalesce(cnpj_alvo, '') <> '') g
          left join public.compras_fornecedor f on f.cnpj = g.cnpj_alvo
          where not exists (select 1 from cot where cot.cnpj = g.cnpj_alvo)) s)$v$);
  execute d;
end $$;

-- Tela do fornecedor: item apontado para outro fornecedor não aparece
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  velho := $v$      where (p_todos or pf.cdfnr = a.cdfnr or a.cdfnr = any (c.so_cnpj))), '[]'::jsonb))$v$;
  if position(velho in d) = 0 then raise exception 'compras_cotacao_listar: where não encontrado'; end if;
  d := replace(d, velho, $v$      where (p_todos or pf.cdfnr = a.cdfnr or a.cdfnr = any (c.so_cnpj))
        and (i.cnpj_alvo is null or i.cnpj_alvo in ('', a.cdfnr))), '[]'::jsonb))$v$);
  execute d;
end $$;
