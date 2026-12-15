-- Preço em rascunho por 15 minutos (ou até o fornecedor confirmar): pode subir ou descer, não mostra quem ganha
-- e não conta para os outros fornecedores. Depois de confirmado (ou vencidos os 15 min, ou fechada a cotação),
-- só pode reduzir. Preços já lançados antes desta mudança ficam confirmados.

alter table public.compras_cotacao add column if not exists primeiro_preco_em timestamptz;
alter table public.compras_cotacao add column if not exists confirmado_em timestamptz;
update public.compras_cotacao set confirmado_em = coalesce(atualizado_em, now())
 where preco is not null and confirmado_em is null;

create or replace function public.compras_cot_rascunho(k public.compras_cotacao, p_fecha timestamptz)
returns boolean language sql stable set search_path = public as $$
  select k.preco is not null and k.confirmado_em is null and k.primeiro_preco_em is not null
     and k.primeiro_preco_em > now() - interval '15 minutes' and (p_fecha is null or p_fecha > now());
$$;

create or replace function public.compras_cot_rascunho_ate(k public.compras_cotacao, p_fecha timestamptz)
returns timestamptz language sql stable set search_path = public as $$
  select case when public.compras_cot_rascunho(k, p_fecha)
              then least(k.primeiro_preco_em + interval '15 minutes', coalesce(p_fecha, 'infinity'::timestamptz)) end;
$$;

-- compras_cotar: primeiro preço abre o rascunho; no rascunho, corrige livre; depois, só reduz
do $$
declare d text; velho text; novo text;
begin
  d := pg_get_functiondef('public.compras_cotar(integer,numeric,numeric,integer,date)'::regprocedure);
  velho := $v$    if k.preco is null then
      update public.compras_cotacao set preco = p_preco, lances = 1 where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr;
    elsif p_preco < k.preco then$v$;
  novo := $v$    if k.preco is null then
      update public.compras_cotacao set preco = p_preco, lances = 1, primeiro_preco_em = now(), confirmado_em = null
       where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr;
    elsif public.compras_cot_rascunho(k, c.fecha_em) then
      update public.compras_cotacao set preco = p_preco where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr;
    elsif p_preco < k.preco then$v$;
  if position(velho in d) = 0 then raise exception 'compras_cotar: trecho do primeiro preço não encontrado'; end if;
  d := replace(d, velho, novo);
  velho := $v$raise exception 'Só é possível reduzir: seu preço atual é R$ %'$v$;
  if position(velho in d) = 0 then raise exception 'compras_cotar: mensagem de redução não encontrada'; end if;
  d := replace(d, velho, $v$raise exception 'Preço já confirmado: só é possível reduzir. Seu preço atual é R$ %'$v$);
  velho := $v$'falta_validade', k.qtd_min > coalesce(q, 0) and k.validade is null);$v$;
  if position(velho in d) = 0 then raise exception 'compras_cotar: retorno não encontrado'; end if;
  d := replace(d, velho, $v$'falta_validade', k.qtd_min > coalesce(q, 0) and k.validade is null,
                            'rascunho', public.compras_cot_rascunho(k, c.fecha_em), 'rascunho_ate', public.compras_cot_rascunho_ate(k, c.fecha_em));$v$);
  execute d;
end $$;

-- Confirmar preços em rascunho (um item ou todos)
create or replace function public.compras_cotacao_confirmar(p_cdpro integer default null, p_ciclo integer default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; n int;
begin
  a := public.compras_exige(array['fornecedor']);
  update public.compras_cotacao k set confirmado_em = now()
    from public.compras_ciclo c
   where c.id = k.ciclo_id and c.status = 'aberto' and (c.fecha_em is null or c.fecha_em > now())
     and k.cnpj = a.cdfnr and k.preco is not null and k.confirmado_em is null
     and (p_ciclo is null or k.ciclo_id = p_ciclo) and (p_cdpro is null or k.cdpro = p_cdpro);
  get diagnostics n = row_count;
  return jsonb_build_object('confirmados', n);
end $$;
revoke all on function public.compras_cotacao_confirmar(integer, integer) from public, anon;
grant execute on function public.compras_cotacao_confirmar(integer, integer) to authenticated;

-- Tela do fornecedor: status 'rascunho'; rascunho dos outros não entra na comparação
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  velho := $v$'status', case when k.preco is null then 'aguarda' when k.cego then 'cego'
                       when k.preco <= coalesce((select min(o.preco) from public.compras_cotacao o
                                                  where o.ciclo_id = c.id and o.cdpro = i.cdpro and o.cnpj <> a.cdfnr), k.preco)$v$;
  if position(velho in d) = 0 then raise exception 'compras_cotacao_listar: status não encontrado'; end if;
  d := replace(d, velho, $v$'rascunho_ate', public.compras_cot_rascunho_ate(k, c.fecha_em), 'confirmado_em', k.confirmado_em,
        'status', case when k.preco is null then 'aguarda' when public.compras_cot_rascunho(k, c.fecha_em) then 'rascunho' when k.cego then 'cego'
                       when k.preco <= coalesce((select min(o.preco) from public.compras_cotacao o
                                                  where o.ciclo_id = c.id and o.cdpro = i.cdpro and o.cnpj <> a.cdfnr
                                                    and not public.compras_cot_rascunho(o, c.fecha_em)), k.preco)$v$);
  execute d;
end $$;

-- Negociação: marca as cotações em rascunho
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  velho := $v$             x.tirado,
             case when x.tirado$v$;
  if position(velho in d) = 0 then raise exception 'compras_negociacao: cot não encontrado'; end if;
  d := replace(d, velho, $v$             x.tirado, public.compras_cot_rascunho(k, c.fecha_em) rascunho,
             case when x.tirado$v$);
  velho := $v$'pos', pos, 'tirado', tirado)$v$;
  if position(velho in d) = 0 then raise exception 'compras_negociacao: json de cotações não encontrado'; end if;
  d := replace(d, velho, $v$'pos', pos, 'tirado', tirado, 'rascunho', rascunho)$v$);
  execute d;
end $$;
