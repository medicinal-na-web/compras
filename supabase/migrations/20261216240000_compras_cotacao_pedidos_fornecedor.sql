-- Tela do fornecedor: seus pedidos fechados (qualquer ciclo, mesmo travado) e marca por item.
do $$
declare d text;
  s1 text := $s$'ciclo', (select min(id) from ab),$s$;
  s2 text := $s$'status', case when k.preco is null$s$;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em compras_cotacao_listar'; end if;
  d := replace(d, s1, $r$'pedidos', coalesce((select jsonb_agg(jsonb_build_object('ciclo', p.ciclo_id, 'fechado_em', p.fechado_em, 'total', p.total, 'itens', p.itens,
                   'alterado', (select count(*) from public.compras_ciclo_pedido_hist h where h.ciclo_id = p.ciclo_id and h.cnpj = p.cnpj and h.acao = 'fechado') > 1)
                 order by p.fechado_em desc)
               from public.compras_ciclo_pedido p join public.compras_ciclo cc on cc.id = p.ciclo_id
              where p.cnpj = a.cdfnr and p.fechado_em > now() - interval '60 days'), '[]'::jsonb),
    $r$ || s1);
  d := replace(d, s2, $r$'pedido_em', (select p.fechado_em from public.compras_ciclo_pedido p
                      where p.ciclo_id = c.id and p.cnpj = a.cdfnr and p.itens @> jsonb_build_array(jsonb_build_object('cdpro', i.cdpro))),
        $r$ || s2);
  execute d;
end $$;
