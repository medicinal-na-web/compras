-- Grupo do fornecedor = mesma raiz de CNPJ E mesmo nome (primeira palavra do fantasia/razão).
-- Ex.: FAGRON + FAGRON(NOVO) juntos; SOVITA, FLORIEN, INFINITY (mesma raiz da Fagron) ficam separados.
create or replace function public.compras_grupo_fornecedor(p_cnpj text)
returns text[] language sql stable security definer set search_path = public as $$
  with alvo as (select regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g') c),
  chave as (select upper(substring(coalesce(f.fantasia, f.razao) from '[A-Za-zÀ-ú]+')) k from public.compras_fornecedor f, alvo where f.cnpj = alvo.c)
  select array(select distinct x from (
    select f.cnpj x from public.compras_fornecedor f, alvo, chave
     where left(f.cnpj, 8) = left(alvo.c, 8) and upper(substring(coalesce(f.fantasia, f.razao) from '[A-Za-zÀ-ú]+')) = chave.k
    union select c from alvo) g order by x);
$$;
revoke all on function public.compras_grupo_fornecedor(text) from public, anon, authenticated;

do $$
declare d text;
begin
  d := pg_get_functiondef('public.compras_pedido_fornecedor_prazo(text,integer,integer,numeric,boolean)'::regprocedure);
  if position($s$grupo as (select cnpj from public.compras_fornecedor where left(cnpj, 8) = raiz union select v_cnpj),$s$ in d) = 0 then raise exception 'grupo não encontrado'; end if;
  d := replace(d, $s$grupo as (select cnpj from public.compras_fornecedor where left(cnpj, 8) = raiz union select v_cnpj),$s$,
                  $s$grupo as (select unnest(public.compras_grupo_fornecedor(v_cnpj)) cnpj),$s$);
  execute d;

  d := pg_get_functiondef('public.compras_ciclo_fornecedor(text,jsonb,timestamptz)'::regprocedure);
  if position($s$array(select distinct x from (select cnpj x from public.compras_fornecedor where left(cnpj, 8) = left(p_cnpj, 8) union select p_cnpj) g order by x))$s$ in d) = 0
     or position($s$and left(cdfnr, 8) = left(p_cnpj, 8);$s$ in d) = 0 then raise exception 'trecho não encontrado em compras_ciclo_fornecedor'; end if;
  d := replace(d, $s$array(select distinct x from (select cnpj x from public.compras_fornecedor where left(cnpj, 8) = left(p_cnpj, 8) union select p_cnpj) g order by x))$s$,
                  $s$public.compras_grupo_fornecedor(p_cnpj))$s$);
  d := replace(d, $s$and left(cdfnr, 8) = left(p_cnpj, 8);$s$, $s$and cdfnr = any (public.compras_grupo_fornecedor(p_cnpj));$s$);
  execute d;
end $$;
