-- Janela de bonificação: com o ciclo já travado (preços fechados), o fornecedor continua vendo a cotação
-- (só leitura) e pode lançar bonificação (por item e extra) até compras_ciclo.bonif_ate.
alter table public.compras_ciclo add column if not exists bonif_ate timestamptz;

-- listagem do fornecedor: inclui ciclos travados com janela de bonificação aberta
do $$
declare d text;
  s1 text := $s$with ab as (select * from public.compras_ciclo where status = 'aberto' and (so_cnpj is null or a.cdfnr = any (so_cnpj)))$s$;
  s2 text := $s$jsonb_build_object('id', id, 'fecha_em', fecha_em, 'fechada', fecha_em <= now())$s$;
  s3 text := $s$'reducao_livre', c.reducao_livre,$s$;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 or position(s3 in d) = 0 then raise exception 'trecho não encontrado em compras_cotacao_listar'; end if;
  d := replace(d, s1, $r$with ab as (select * from public.compras_ciclo where (status = 'aberto' or (status = 'travado' and bonif_ate > now())) and (so_cnpj is null or a.cdfnr = any (so_cnpj)))$r$);
  d := replace(d, s2, $r$jsonb_build_object('id', id, 'fecha_em', fecha_em, 'fechada', status <> 'aberto' or fecha_em <= now(), 'bonif_ate', case when bonif_ate > now() then bonif_ate end)$r$);
  d := replace(d, s3, $r$'reducao_livre', c.reducao_livre, 'bonif_aberta', coalesce(c.bonif_ate > now(), false),$r$);
  d := replace(d, $r$'ciclo', c.id, 'fecha_em', c.fecha_em, 'fechada', c.fecha_em <= now(),$r$, $r$'ciclo', c.id, 'fecha_em', c.fecha_em, 'fechada', c.status <> 'aberto' or c.fecha_em <= now(),$r$);
  execute d;
end $$;

-- bonificação extra: fornecedor pode lançar na janela
do $$
declare d text;
  s1 text := $s$    if c.status <> 'aberto' or (c.so_cnpj is not null and not a.cdfnr = any (c.so_cnpj)) then
      raise exception 'Este ciclo não está aberto para você' using errcode = '22023';
    end if;
    if c.fecha_em is not null and c.fecha_em <= now() then$s$;
begin
  d := pg_get_functiondef('public._compras_bonif_extra_pode(integer,text)'::regprocedure);
  if position(s1 in d) = 0 then raise exception 'trecho não encontrado em _compras_bonif_extra_pode'; end if;
  d := replace(d, s1, $r$    if not (c.status = 'aberto' or (c.status = 'travado' and c.bonif_ate > now())) or (c.so_cnpj is not null and not a.cdfnr = any (c.so_cnpj)) then
      raise exception 'Este ciclo não está aberto para você' using errcode = '22023';
    end if;
    if c.fecha_em is not null and c.fecha_em <= now() and not coalesce(c.bonif_ate > now(), false) then$r$);
  execute d;
end $$;

do $$
declare d text; s1 text := $s$where b.cnpj = a.cdfnr and c.status = 'aberto'$s$;
begin
  d := pg_get_functiondef('public.compras_bonif_extra_listar(integer)'::regprocedure);
  if position(s1 in d) = 0 then raise exception 'trecho não encontrado em compras_bonif_extra_listar'; end if;
  d := replace(d, s1, $r$where b.cnpj = a.cdfnr and (c.status = 'aberto' or (c.status = 'travado' and c.bonif_ate > now()))$r$);
  execute d;
end $$;

-- bonificação por item: também na janela (só aumentar, pois o preço já está confirmado)
do $$
declare d text;
  s1 text := $s$  where cc.status = 'aberto' and (p_ciclo is null or cc.id = p_ciclo)$s$;
  s2 text := $s$  if c.fecha_em is not null and c.fecha_em <= now() then
    raise exception 'A cotação fechou em %. Não é mais possível alterar.', to_char(c.fecha_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI') using errcode = '22023';$s$;
begin
  d := pg_get_functiondef('public.compras_cotar_bonificacao(integer,numeric,integer)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em compras_cotar_bonificacao'; end if;
  d := replace(d, s1, $r$  where (cc.status = 'aberto' or (cc.status = 'travado' and cc.bonif_ate > now())) and (p_ciclo is null or cc.id = p_ciclo)$r$);
  d := replace(d, s2, $r$  if c.fecha_em is not null and c.fecha_em <= now() and not coalesce(c.bonif_ate > now(), false) then
    raise exception 'A cotação fechou em %. Não é mais possível alterar.', to_char(c.fecha_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI') using errcode = '22023';$r$);
  execute d;
end $$;

-- "fechada" e prazo do topo só contam ciclos ainda abertos para preço
do $$
declare d text;
  s1 text := $s$'fecha_em', (select min(fecha_em) from ab where fecha_em > now()),$s$;
  s2 text := $s$'fechada', not exists (select 1 from ab where fecha_em > now()) and exists (select 1 from ab),$s$;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho do topo não encontrado'; end if;
  d := replace(d, s1, $r$'fecha_em', (select min(fecha_em) from ab where status = 'aberto' and fecha_em > now()),$r$);
  d := replace(d, s2, $r$'fechada', not exists (select 1 from ab where status = 'aberto' and fecha_em > now()) and exists (select 1 from ab),$r$);
  execute d;
end $$;
