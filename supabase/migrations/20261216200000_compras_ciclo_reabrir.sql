-- Reabrir a cotação de um ciclo travado (ou prorrogar um aberto vencido) com novo prazo.
-- As quantidades travadas continuam valendo. Usado pela CONSULTA ao incluir produto com a cotação travada.
create or replace function public.compras_ciclo_reabrir(p_ciclo integer, p_fecha_em timestamptz)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if p_fecha_em is null or p_fecha_em <= now() + interval '10 minutes' then
    raise exception 'O novo prazo precisa ser pelo menos 10 minutos depois de agora' using errcode = '22023';
  end if;
  update public.compras_ciclo set status = 'aberto', fecha_em = p_fecha_em, travado_em = null, travado_por = null
   where id = p_ciclo and status in ('aberto', 'travado');
  if not found then raise exception 'O ciclo % não está em negociação', p_ciclo using errcode = '22023'; end if;
  return jsonb_build_object('ciclo', p_ciclo, 'fecha_em', p_fecha_em, 'reaberto_por', a.email);
end $$;
revoke all on function public.compras_ciclo_reabrir(integer, timestamptz) from public, anon;
grant execute on function public.compras_ciclo_reabrir(integer, timestamptz) to authenticated;

-- CONSULTA: quantidade sugerida (para a inclusão)
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_consulta(text,text)'::regprocedure);
  velho := $v$l.estoque_filial1 estoque_f1, l.estoque_filial2 estoque_f2,$v$;
  if position(velho in d) = 0 then raise exception 'compras_consulta: estoque_f1 não encontrado'; end if;
  d := replace(d, velho, $v$l.estoque_filial1 estoque_f1, l.estoque_filial2 estoque_f2,
             coalesce(nullif(l.quantidade_compra, 0), nullif(l.quantidade_sugerida, 0)) qtd_sugerida,$v$);
  execute d;
end $$;
