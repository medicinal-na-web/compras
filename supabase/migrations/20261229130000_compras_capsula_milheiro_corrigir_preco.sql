-- Cápsulas vazias (unidade UN, CAPSULA GEL / VEG / HPMC): preço informado por milheiro.
-- O portal grava por unidade; se chegar valor >= R$ 1 (claramente por milheiro), divide por 1000.
do $$
declare d text; s text := E'begin\n';
begin
  d := pg_get_functiondef('public.compras_cotar(integer,numeric,numeric,integer,date)'::regprocedure);
  if position(s in d) = 0 then raise exception 'begin não encontrado em compras_cotar'; end if;
  d := overlay(d placing E'begin\n  if p_preco >= 1 and exists (select 1 from public.compras_produto where cdpro = p_cdpro and unida = ''UN'' and (descr ilike ''CAPSULA GEL%'' or descr ilike ''CAPSULA VEG%'' or descr ilike ''CAPSULA%HPMC%'')) then\n    p_preco := round(p_preco / 1000, 6);\n  end if;\n' from position(s in d) for length(s));
  execute d;
end $$;

-- Comprador corrige preço de qualquer cotação recebida (fica no histórico); itens incluídos seguem como antes.
do $$
declare d text;
  s1 text := $s$  if i.cdpro is null or i.cnpj_alvo is null then
    raise exception 'Só itens incluídos na Negociação aceitam preço do comprador' using errcode = '22023';
  end if;
  if i.cnpj_alvo <> '' and i.cnpj_alvo <> p_cnpj then$s$;
  s2 text := $s$begin
  a := public.compras_exige(array['admin', 'comprador']);$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao_preco(integer,integer,text,numeric)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em compras_negociacao_preco'; end if;
  d := replace(d, s1, $r$  if i.cdpro is null then raise exception 'Item fora do ciclo' using errcode = '22023'; end if;
  if i.cnpj_alvo is null and not exists (select 1 from public.compras_cotacao where ciclo_id = p_ciclo and cdpro = p_cdpro and cnpj = p_cnpj) then
    raise exception 'Este fornecedor não cotou o item: só dá para corrigir um preço recebido' using errcode = '22023';
  end if;
  if i.cnpj_alvo is null and p_preco is null then raise exception 'Informe o preço corrigido' using errcode = '22023'; end if;
  if i.cnpj_alvo is not null and i.cnpj_alvo <> '' and i.cnpj_alvo <> p_cnpj then$r$);
  d := replace(d, s2, s2 || $r$
  if p_preco >= 1 and exists (select 1 from public.compras_produto where cdpro = p_cdpro and unida = 'UN' and (descr ilike 'CAPSULA GEL%' or descr ilike 'CAPSULA VEG%' or descr ilike 'CAPSULA%HPMC%')) then
    p_preco := round(p_preco / 1000, 6);
  end if;$r$);
  execute d;
end $$;
