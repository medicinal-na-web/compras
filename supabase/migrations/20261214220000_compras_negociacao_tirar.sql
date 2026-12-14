-- Negociação: "Tirar para todos" (item sai da negociação: nenhum fornecedor ganha) e
-- "Tirar para este fornecedor" (a cotação daquele fornecedor não vale para o item).
-- cnpj = '' significa "todos".
create table if not exists public.compras_ciclo_exclusao (
  ciclo_id integer not null references public.compras_ciclo (id),
  cdpro integer not null,
  cnpj text not null default '',
  feito_por text,
  feito_em timestamptz not null default now(),
  primary key (ciclo_id, cdpro, cnpj)
);
alter table public.compras_ciclo_exclusao enable row level security;
revoke all on public.compras_ciclo_exclusao from anon, authenticated;
create table if not exists public.compras_ciclo_exclusao_hist (
  id bigint generated always as identity primary key,
  ciclo_id integer not null, cdpro integer not null, cnpj text not null, acao text not null check (acao in ('tirou', 'voltou')),
  feito_por text, feito_em timestamptz not null default now()
);
alter table public.compras_ciclo_exclusao_hist enable row level security;
revoke all on public.compras_ciclo_exclusao_hist from anon, authenticated;

create or replace function public.compras_negociacao_tirar(p_ciclo integer, p_cdpro integer, p_cnpj text default null, p_tirar boolean default true)
returns void language plpgsql security definer set search_path to 'public' as $function$
declare a public.compras_acesso; alvo text := coalesce(nullif(p_cnpj, ''), '');
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if not exists (select 1 from public.compras_ciclo where id = p_ciclo and status in ('aberto', 'travado')) then
    raise exception 'O ciclo % não está em negociação', p_ciclo using errcode = '22023';
  end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo
             and (alvo = '' or cnpj = alvo) and itens @> jsonb_build_array(jsonb_build_object('cdpro', p_cdpro))) then
    raise exception 'Este item está num pedido já fechado. Reabra o pedido do fornecedor antes.' using errcode = '22023';
  end if;
  if p_tirar then
    insert into public.compras_ciclo_exclusao (ciclo_id, cdpro, cnpj, feito_por) values (p_ciclo, p_cdpro, alvo, a.email)
    on conflict do nothing;
    delete from public.compras_ciclo_escolha where ciclo_id = p_ciclo and cdpro = p_cdpro and (alvo = '' or cnpj = alvo);
  else
    delete from public.compras_ciclo_exclusao where ciclo_id = p_ciclo and cdpro = p_cdpro and cnpj = alvo;
  end if;
  insert into public.compras_ciclo_exclusao_hist (ciclo_id, cdpro, cnpj, acao, feito_por)
  values (p_ciclo, p_cdpro, alvo, case when p_tirar then 'tirou' else 'voltou' end, a.email);
end $function$;
revoke all on function public.compras_negociacao_tirar(integer, integer, text, boolean) from public, anon;
grant execute on function public.compras_negociacao_tirar(integer, integer, text, boolean) to authenticated;

-- escolher: não aceita fornecedor tirado
do $$
declare d text := pg_get_functiondef('public.compras_negociacao_escolher(integer,integer,text)'::regprocedure);
begin
  d := replace(d, $x$  if p_cnpj is null then
    delete from public.compras_ciclo_escolha$x$, $x$  if p_cnpj is not null and exists (select 1 from public.compras_ciclo_exclusao where ciclo_id = p_ciclo and cdpro = p_cdpro and cnpj in ('', p_cnpj)) then
    raise exception 'Este item foi tirado da negociação para esse fornecedor' using errcode = '22023';
  end if;
  if p_cnpj is null then
    delete from public.compras_ciclo_escolha$x$);
  if d not like '%foi tirado da negociação%' then raise exception 'escolher: trecho não encontrado'; end if;
  execute d;
end $$;

-- negociação: cotação tirada aparece marcada, mas não entra no ranking nem pode ser escolhida
do $$
declare d text := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
begin
  d := replace(d,
    $x$             row_number() over (partition by k.cdpro order by k.preco, k.atualizado_em) pos
      from public.compras_cotacao k join it on it.cdpro = k.cdpro
      left join public.compras_fornecedor f on f.cnpj = k.cnpj
      where k.ciclo_id = c.id and k.preco is not null
    ), esc as ($x$,
    $x$             x.tirado,
             case when x.tirado then null else row_number() over (partition by k.cdpro, x.tirado order by k.preco, k.atualizado_em) end pos
      from public.compras_cotacao k join it on it.cdpro = k.cdpro
      left join public.compras_fornecedor f on f.cnpj = k.cnpj
      cross join lateral (select exists (select 1 from public.compras_ciclo_exclusao x
                                         where x.ciclo_id = c.id and x.cdpro = k.cdpro and x.cnpj in ('', k.cnpj)) tirado) x
      where k.ciclo_id = c.id and k.preco is not null
    ), esc as ($x$);
  d := replace(d, $x$join cot on cot.cdpro = e.cdpro and cot.cnpj = e.cnpj
                                  where e.ciclo_id$x$, $x$join cot on cot.cdpro = e.cdpro and cot.cnpj = e.cnpj and not cot.tirado
                                  where e.ciclo_id$x$);
  d := replace(d, $x$select it.*, (select count(*) from cot where cot.cdpro = it.cdpro) n_cot,$x$,
                  $x$select it.*, (select count(*) from cot where cot.cdpro = it.cdpro and not cot.tirado) n_cot,
             exists (select 1 from public.compras_ciclo_exclusao x where x.ciclo_id = c.id and x.cdpro = it.cdpro and x.cnpj = '') tirado_todos,$x$);
  d := replace(d, $x$'reduziu', cego, 'total', total, 'atualizado_em', atualizado_em, 'pos', pos) order by pos)$x$,
                  $x$'reduziu', cego, 'total', total, 'atualizado_em', atualizado_em, 'pos', pos, 'tirado', tirado) order by pos nulls last, preco)$x$);
  d := replace(d, $x$'escolha_manual', escolha_manual, 'pedido_fechado', pedido_fechado,$x$,
                  $x$'escolha_manual', escolha_manual, 'pedido_fechado', pedido_fechado, 'tirado_todos', tirado_todos,$x$);
  if d not like '%x.tirado,%' or d not like '%and not cot.tirado%' or d not like '%tirado_todos,%'
     or d not like $x$%'tirado', tirado)%$x$ or d not like $x$%'tirado_todos', tirado_todos%$x$ then
    raise exception 'negociacao: trecho não encontrado';
  end if;
  execute d;
end $$;
