-- CONSULTA: estoque separado por filial (F1 e F2)
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_consulta(text,text)'::regprocedure);
  velho := $v$coalesce(l.estoque_filial1, 0) + coalesce(l.estoque_filial2, 0) estoque,$v$;
  if position(velho in d) = 0 then raise exception 'compras_consulta: estoque não encontrado'; end if;
  d := replace(d, velho, $v$coalesce(l.estoque_filial1, 0) + coalesce(l.estoque_filial2, 0) estoque,
             l.estoque_filial1 estoque_f1, l.estoque_filial2 estoque_f2,$v$);
  execute d;
end $$;
