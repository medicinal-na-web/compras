-- Bonificação extra: produtos (do cadastro ou digitados) que o fornecedor manda sem cobrar para cobrir
-- diferença de preço. Fornecedor lança no portal enquanto o ciclo está aberto para ele; o comprador também
-- pode lançar (ex.: ciclo já fechado para o fornecedor) até fechar o pedido. Sai no e-mail do pedido.
create table if not exists public.compras_ciclo_bonif_extra (
  id bigserial primary key,
  ciclo_id integer not null references public.compras_ciclo(id),
  cnpj text not null,
  cdpro integer,
  descr text not null,
  unida text,
  quantidade numeric not null check (quantidade > 0),
  criado_por text not null,
  criado_em timestamptz not null default now()
);
create index if not exists compras_ciclo_bonif_extra_ciclo on public.compras_ciclo_bonif_extra (ciclo_id, cnpj);
alter table public.compras_ciclo_bonif_extra enable row level security;
revoke all on public.compras_ciclo_bonif_extra from anon, authenticated;

-- busca de produtos para o fornecedor escolher (só código, descrição e unidade)
create or replace function public.compras_bonif_produto_buscar(p_q text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.compras_exige(array['fornecedor', 'admin', 'comprador']);
  if length(trim(coalesce(p_q, ''))) < 3 then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('cdpro', cdpro, 'descr', descr, 'unida', unida) order by descr)
    from (select p.cdpro, trim(p.descr) descr, p.unida from public.compras_produto p
           where p.descr ilike '%' || trim(p_q) || '%' and p.descr not like 'YY%' and p.descr not like '@%'
           order by (p.descr ilike trim(p_q) || '%') desc, p.descr limit 25) s), '[]'::jsonb);
end $$;

-- quem pode mexer: fornecedor (ciclo aberto e no prazo) ou comprador/admin (ciclo aberto/travado); nunca com pedido fechado
create or replace function public._compras_bonif_extra_pode(p_ciclo integer, p_cnpj text)
returns public.compras_acesso language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo;
begin
  a := public.compras_exige(array['fornecedor', 'admin', 'comprador']);
  select * into c from public.compras_ciclo where id = p_ciclo;
  if c.id is null then raise exception 'Ciclo % não encontrado', p_ciclo using errcode = '22023'; end if;
  if a.papel = 'fornecedor' then
    if p_cnpj is distinct from a.cdfnr then raise exception 'Sem permissão' using errcode = '42501'; end if;
    if c.status <> 'aberto' or (c.so_cnpj is not null and not a.cdfnr = any (c.so_cnpj)) then
      raise exception 'Este ciclo não está aberto para você' using errcode = '22023';
    end if;
    if c.fecha_em is not null and c.fecha_em <= now() then
      raise exception 'A cotação fechou em %. Fale com o comprador para incluir a bonificação.', to_char(c.fecha_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI') using errcode = '22023';
    end if;
  elsif c.status not in ('aberto', 'travado') then
    raise exception 'O ciclo % não está em negociação', p_ciclo using errcode = '22023';
  end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo and cnpj = p_cnpj) then
    raise exception 'O pedido deste fornecedor já foi fechado. Reabra o pedido para mudar a bonificação.' using errcode = '22023';
  end if;
  return a;
end $$;
revoke all on function public._compras_bonif_extra_pode(integer, text) from public, anon, authenticated;

create or replace function public.compras_bonif_extra_salvar(p_ciclo integer, p_cdpro integer, p_descr text, p_unida text, p_qtd numeric, p_cnpj text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; cn text; d text; u text; r public.compras_ciclo_bonif_extra;
begin
  a := public.compras_exige(array['fornecedor', 'admin', 'comprador']);
  cn := case when a.papel = 'fornecedor' then a.cdfnr else p_cnpj end;
  if cn is null or cn = '' then raise exception 'Informe o fornecedor' using errcode = '22023'; end if;
  perform public._compras_bonif_extra_pode(p_ciclo, cn);
  if p_qtd is null or p_qtd <= 0 then raise exception 'Informe a quantidade bonificada' using errcode = '22023'; end if;
  if p_cdpro is not null then
    select trim(descr), unida into d, u from public.compras_produto where cdpro = p_cdpro;
    if d is null then raise exception 'Produto % não encontrado', p_cdpro using errcode = '22023'; end if;
  else
    d := upper(trim(coalesce(p_descr, ''))); u := nullif(upper(trim(coalesce(p_unida, ''))), '');
    if length(d) < 3 then raise exception 'Escolha um produto da lista ou digite a descrição do item' using errcode = '22023'; end if;
  end if;
  insert into public.compras_ciclo_bonif_extra (ciclo_id, cnpj, cdpro, descr, unida, quantidade, criado_por)
  values (p_ciclo, cn, p_cdpro, d, u, p_qtd, a.email) returning * into r;
  return to_jsonb(r) - 'criado_por';
end $$;

create or replace function public.compras_bonif_extra_remover(p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r public.compras_ciclo_bonif_extra;
begin
  perform public.compras_exige(array['fornecedor', 'admin', 'comprador']);
  select * into r from public.compras_ciclo_bonif_extra where id = p_id;
  if r.id is null then raise exception 'Item não encontrado' using errcode = '22023'; end if;
  perform public._compras_bonif_extra_pode(r.ciclo_id, r.cnpj);
  delete from public.compras_ciclo_bonif_extra where id = p_id;
  return jsonb_build_object('removido', p_id);
end $$;

-- listagem: fornecedor vê os seus nos ciclos abertos para ele; comprador/admin vê por ciclo, com valor de referência
create or replace function public.compras_bonif_extra_listar(p_ciclo integer default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.compras_acesso;
begin
  a := public.compras_exige(array['fornecedor', 'admin', 'comprador']);
  if a.papel = 'fornecedor' then
    return coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'ciclo', b.ciclo_id, 'cdpro', b.cdpro, 'descr', b.descr, 'unida', b.unida,
                                                         'quantidade', b.quantidade, 'criado_em', b.criado_em) order by b.ciclo_id, b.id)
      from public.compras_ciclo_bonif_extra b join public.compras_ciclo c on c.id = b.ciclo_id
     where b.cnpj = a.cdfnr and c.status = 'aberto' and (p_ciclo is null or b.ciclo_id = p_ciclo)), '[]'::jsonb);
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'cnpj', b.cnpj, 'cdpro', b.cdpro, 'descr', b.descr, 'unida', b.unida,
                                                       'quantidade', b.quantidade, 'por', b.criado_por, 'em', b.criado_em,
                                                       'preco_ref', coalesce(nullif(p.prcomn, 0), p.prcom),
                                                       'valor_ref', b.quantidade * coalesce(nullif(p.prcomn, 0), p.prcom)) order by b.cnpj, b.id)
    from public.compras_ciclo_bonif_extra b left join public.compras_produto p on p.cdpro = b.cdpro
   where b.ciclo_id = p_ciclo), '[]'::jsonb);
end $$;

revoke all on function public.compras_bonif_produto_buscar(text) from public, anon;
revoke all on function public.compras_bonif_extra_salvar(integer, integer, text, text, numeric, text) from public, anon;
revoke all on function public.compras_bonif_extra_remover(bigint) from public, anon;
revoke all on function public.compras_bonif_extra_listar(integer) from public, anon;
grant execute on function public.compras_bonif_produto_buscar(text) to authenticated;
grant execute on function public.compras_bonif_extra_salvar(integer, integer, text, text, numeric, text) to authenticated;
grant execute on function public.compras_bonif_extra_remover(bigint) to authenticated;
grant execute on function public.compras_bonif_extra_listar(integer) to authenticated;

-- e-mail do pedido: lista a bonificação extra
do $$
declare d text;
  s1 text := $s$corpo text; assunto text; eid bigint; lista text; pend text;$s$;
  s2 text := $s$    into lista from jsonb_array_elements(its) x;
$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao_fechar_pedido(integer,text,boolean)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em fechar_pedido'; end if;
  d := replace(d, s1, $r$corpo text; assunto text; eid bigint; lista text; pend text; bx text;$r$);
  d := replace(d, s2, $r$    into lista from jsonb_array_elements(its) x;
  select string_agg(format('- %s: %s %s', b.descr, public.compras_num_br(b.quantidade, null), coalesce(b.unida, '')), E'\n' order by b.id)
    into bx from public.compras_ciclo_bonif_extra b where b.ciclo_id = p_ciclo and b.cnpj = p_cnpj;
  if bx is not null then lista := lista || E'\n\nBONIFICAÇÃO (enviar sem cobrança):\n' || bx; end if;
$r$);
  execute d;
end $$;
