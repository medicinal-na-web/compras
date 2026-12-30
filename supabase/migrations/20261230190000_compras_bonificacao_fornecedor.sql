-- Bonificação preenchida pelo fornecedor: quantidade que ele manda sem cobrar, por item.
-- Rascunho: livre. Preço confirmado: a bonificação só pode aumentar (diminuir encarece o custo efetivo).
-- A disputa de menor preço (tela do fornecedor e negociação) usa o custo efetivo.
alter table public.compras_cotacao_hist add column if not exists bonificacao numeric;

create or replace function public.compras_preco_efetivo(p_preco numeric, p_bonif numeric, p_qtd numeric)
returns numeric language sql immutable as $$
  select case when coalesce(p_bonif, 0) > 0 and coalesce(p_qtd, 0) > 0 then p_preco * p_qtd / (p_qtd + p_bonif) else p_preco end
$$;

create or replace function public.compras_cotar_bonificacao(p_cdpro integer, p_qtd numeric, p_ciclo integer default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; c public.compras_ciclo; k public.compras_cotacao; q numeric; f numeric;
begin
  a := public.compras_exige(array['fornecedor']);
  if p_qtd is null or p_qtd < 0 then raise exception 'Informe a quantidade bonificada (0 para nenhuma)' using errcode = '22023'; end if;
  if p_qtd > 0 and p_qtd < 1000 and exists (select 1 from public.compras_produto where cdpro = p_cdpro and unida = 'UN'
       and (descr ilike 'CAPSULA GEL%' or descr ilike 'CAPSULA VEG%' or descr ilike 'CAPSULA%HPMC%' or descr ilike 'DRCAPS%')) then
    p_qtd := p_qtd * 1000;
  end if;
  select cc.* into c from public.compras_ciclo cc
  where cc.status = 'aberto' and (p_ciclo is null or cc.id = p_ciclo)
    and (cc.so_cnpj is null or a.cdfnr = any (cc.so_cnpj))
    and exists (select 1 from public.compras_ciclo_item i where i.ciclo_id = cc.id and i.cdpro = p_cdpro and i.retirado_em is null)
  order by cc.id desc limit 1;
  if c.id is null then raise exception 'Este item não está em uma cotação aberta' using errcode = '22023'; end if;
  if c.fecha_em is not null and c.fecha_em <= now() then
    raise exception 'A cotação fechou em %. Não é mais possível alterar.', to_char(c.fecha_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI') using errcode = '22023';
  end if;
  if exists (select 1 from public.compras_ciclo_pedido where ciclo_id = c.id and cnpj = a.cdfnr) then
    raise exception 'Seu pedido deste ciclo já foi fechado pela Medicinal. Não é mais possível alterar.' using errcode = '22023';
  end if;
  select * into k from public.compras_cotacao where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr for update;
  if k.preco is null then raise exception 'Informe o preço antes da bonificação' using errcode = '22023'; end if;
  if not public.compras_cot_rascunho(k, c.fecha_em) and p_qtd < coalesce(k.bonificacao, 0) then
    raise exception 'Preço já confirmado: a bonificação só pode aumentar. Bonificação atual: %', public.compras_num_br(k.bonificacao, null) using errcode = '22023';
  end if;
  if p_qtd = coalesce(k.bonificacao, 0) then
    return jsonb_build_object('ciclo', c.id, 'bonificacao', k.bonificacao);
  end if;
  update public.compras_cotacao set bonificacao = nullif(p_qtd, 0), bonificacao_por = a.email, bonificacao_em = now(),
         atualizado_em = now(), atualizado_por = a.email,
         lances = case when public.compras_cot_rascunho(k, c.fecha_em) then lances else lances + 1 end,
         cego = case when public.compras_cot_rascunho(k, c.fecha_em) then cego else true end
   where ciclo_id = c.id and cdpro = p_cdpro and cnpj = a.cdfnr returning * into k;
  insert into public.compras_cotacao_hist (ciclo_id, cdpro, cnpj, preco, qtd_min, validade, bonificacao, feito_por)
  values (c.id, p_cdpro, a.cdfnr, k.preco, k.qtd_min, k.validade, k.bonificacao, a.email);
  select quantidade into q from public.compras_ciclo_qtd(c.id) where cdpro = p_cdpro;
  f := greatest(coalesce(q, 0), coalesce(k.qtd_min, 0));
  return jsonb_build_object('ciclo', c.id, 'bonificacao', k.bonificacao, 'preco', k.preco,
                            'preco_efetivo', public.compras_preco_efetivo(k.preco, k.bonificacao, f));
end $$;
revoke all on function public.compras_cotar_bonificacao(integer, numeric, integer) from public, anon;
grant execute on function public.compras_cotar_bonificacao(integer, numeric, integer) to authenticated;

-- compras_cotar: histórico guarda a bonificação vigente
do $$
declare d text;
  s1 text := $s$  insert into public.compras_cotacao_hist (ciclo_id, cdpro, cnpj, preco, qtd_min, validade, feito_por)
  values (c.id, p_cdpro, a.cdfnr, k.preco, k.qtd_min, k.validade, a.email);$s$;
begin
  d := pg_get_functiondef('public.compras_cotar(integer,numeric,numeric,integer,date)'::regprocedure);
  if position(s1 in d) = 0 then raise exception 'hist não encontrado em compras_cotar'; end if;
  d := replace(d, s1, $r$  insert into public.compras_cotacao_hist (ciclo_id, cdpro, cnpj, preco, qtd_min, validade, bonificacao, feito_por)
  values (c.id, p_cdpro, a.cdfnr, k.preco, k.qtd_min, k.validade, k.bonificacao, a.email);$r$);
  execute d;
end $$;

-- Tela do fornecedor: bonificação, custo efetivo e "quem ganha" pelo custo efetivo
do $$
declare d text;
  s1 text := $s$'total', k.preco * greatest(q.quantidade, coalesce(k.qtd_min, 0)),$s$;
  s2 text := $s$when k.preco <= coalesce((select min(o.preco) from public.compras_cotacao o
                                                  where o.ciclo_id = c.id and o.cdpro = i.cdpro and o.cnpj <> a.cdfnr
                                                    and not public.compras_cot_rascunho(o, c.fecha_em)), k.preco)$s$;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em compras_cotacao_listar'; end if;
  d := replace(d, s1, $r$'total', k.preco * greatest(q.quantidade, coalesce(k.qtd_min, 0)),
        'bonificacao', k.bonificacao,
        'preco_efetivo', public.compras_preco_efetivo(k.preco, k.bonificacao, greatest(q.quantidade, coalesce(k.qtd_min, 0))),$r$);
  d := replace(d, s2, $r$when public.compras_preco_efetivo(k.preco, k.bonificacao, greatest(q.quantidade, coalesce(k.qtd_min, 0)))
                            <= coalesce((select min(public.compras_preco_efetivo(o.preco, o.bonificacao, greatest(q.quantidade, coalesce(o.qtd_min, 0))))
                                                  from public.compras_cotacao o
                                                  where o.ciclo_id = c.id and o.cdpro = i.cdpro and o.cnpj <> a.cdfnr and o.preco is not null
                                                    and not public.compras_cot_rascunho(o, c.fecha_em)), k.preco)$r$);
  execute d;
end $$;
