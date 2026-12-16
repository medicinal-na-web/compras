-- CONSULTA: para item no ciclo em negociação, quem está com a cotação (escolha manual ou menor preço) e quantas cotações
do $$
declare d text; velho text;
begin
  d := pg_get_functiondef('public.compras_consulta(text,text)'::regprocedure);
  velho := $v$and i.retirado_em is null) no_ciclo$v$;
  if position(velho in d) = 0 then raise exception 'compras_consulta: no_ciclo não encontrado'; end if;
  d := replace(d, velho, $v$and i.retirado_em is null) no_ciclo,
             (select jsonb_build_object('fornecedor', coalesce(f.fantasia, f.razao, k.cnpj), 'cnpj', k.cnpj, 'preco', k.preco, 'manual', k.manual,
                                        'cotacoes', k.n, 'eu', k.cnpj = cn)
                from (select k.cnpj, k.preco, e.cnpj is not null manual, count(*) over () n
                        from public.compras_cotacao k
                        left join public.compras_ciclo_escolha e on e.ciclo_id = k.ciclo_id and e.cdpro = k.cdpro and e.cnpj = k.cnpj
                       where k.ciclo_id = cic and k.cdpro = p.cdpro and k.preco is not null
                         and not exists (select 1 from public.compras_ciclo_exclusao x where x.ciclo_id = cic and x.cdpro = k.cdpro and x.cnpj in ('', k.cnpj))
                       order by (e.cnpj is not null) desc, k.preco, k.atualizado_em limit 1) k
                left join public.compras_fornecedor f on f.cnpj = k.cnpj) cotacao_ciclo$v$);
  execute d;
end $$;
