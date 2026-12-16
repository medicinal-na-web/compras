-- Negociação: comprador edita a quantidade do item com justificativa obrigatória (histórico em compras_ciclo_qtd_hist)
create table if not exists public.compras_ciclo_qtd_hist (
  id bigserial primary key,
  ciclo_id integer not null references public.compras_ciclo(id),
  cdpro integer not null,
  de numeric, para numeric not null,
  motivo text not null,
  feito_por text not null,
  feito_em timestamptz not null default now()
);
alter table public.compras_ciclo_qtd_hist enable row level security;
revoke all on public.compras_ciclo_qtd_hist from anon, authenticated;
create index if not exists compras_ciclo_qtd_hist_item on public.compras_ciclo_qtd_hist (ciclo_id, cdpro, feito_em desc);

create or replace function public.compras_negociacao_quantidade(p_ciclo integer, p_cdpro integer, p_quantidade numeric, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; de numeric;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if not exists (select 1 from public.compras_ciclo where id = p_ciclo and status in ('aberto', 'travado')) then
    raise exception 'O ciclo % não está em negociação', p_ciclo using errcode = '22023';
  end if;
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Informe uma quantidade maior que zero' using errcode = '22023'; end if;
  if length(btrim(coalesce(p_motivo, ''))) < 5 then raise exception 'Escreva a justificativa da mudança de quantidade' using errcode = '22023'; end if;
  if not exists (select 1 from public.compras_ciclo_item where ciclo_id = p_ciclo and cdpro = p_cdpro and retirado_em is null) then
    raise exception 'Item % não está no ciclo %', p_cdpro, p_ciclo using errcode = '22023';
  end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo
             and itens @> jsonb_build_array(jsonb_build_object('cdpro', p_cdpro))) then
    raise exception 'Este item está num pedido já fechado. Reabra o pedido do fornecedor antes.' using errcode = '22023';
  end if;
  select quantidade into de from public.compras_ciclo_qtd(p_ciclo) where cdpro = p_cdpro;
  update public.compras_ciclo_item
     set quantidade = p_quantidade, qtd_travada = case when qtd_travada is not null then p_quantidade end
   where ciclo_id = p_ciclo and cdpro = p_cdpro;
  insert into public.compras_ciclo_qtd_hist (ciclo_id, cdpro, de, para, motivo, feito_por)
  values (p_ciclo, p_cdpro, de, p_quantidade, btrim(p_motivo), a.email);
  return jsonb_build_object('cdpro', p_cdpro, 'de', de, 'para', p_quantidade);
end $$;
revoke all on function public.compras_negociacao_quantidade(integer, integer, numeric, text) from public, anon;
grant execute on function public.compras_negociacao_quantidade(integer, integer, numeric, text) to authenticated;

-- Negociação: última mudança de quantidade do item
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  velho := $v$'estoque', estoque, 'cnpj_alvo', cnpj_alvo)$v$;
  if position(velho in d) = 0 then raise exception 'compras_negociacao: json do item não encontrado'; end if;
  d := replace(d, velho, $v$'estoque', estoque, 'cnpj_alvo', cnpj_alvo,
          'qtd_ajuste', (select jsonb_build_object('de', h.de, 'para', h.para, 'motivo', h.motivo, 'por', h.feito_por, 'em', h.feito_em)
                           from public.compras_ciclo_qtd_hist h where h.ciclo_id = c.id and h.cdpro = item.cdpro
                          order by h.feito_em desc limit 1))$v$);
  execute d;
end $$;
