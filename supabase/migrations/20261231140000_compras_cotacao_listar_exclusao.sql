-- Item marcado TIRAR na Negociação (para todos ou para este fornecedor) some da tela do fornecedor.
do $$
declare d text; s text := $s$        and (i.cnpj_alvo is null or i.cnpj_alvo in ('', a.cdfnr))), '[]'::jsonb))$s$;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  if position(s in d) = 0 then raise exception 'trecho não encontrado em compras_cotacao_listar'; end if;
  d := replace(d, s, $r$        and (i.cnpj_alvo is null or i.cnpj_alvo in ('', a.cdfnr))
        and not exists (select 1 from public.compras_ciclo_exclusao e
                        where e.ciclo_id = c.id and e.cdpro = i.cdpro and e.cnpj in ('', a.cdfnr))), '[]'::jsonb))$r$);
  execute d;
end $$;
