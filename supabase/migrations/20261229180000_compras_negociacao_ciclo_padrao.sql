-- Negociação abre no ciclo aberto com cotação mais recente (antes: o de prazo mais próximo).
do $$
declare d text;
  s text := $s$(select id from public.compras_ciclo where status in ('aberto', 'travado') order by (status = 'aberto') desc, fecha_em, id desc limit 1)$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  if position(s in d) = 0 then raise exception 'trecho não encontrado'; end if;
  d := replace(d, s, $r$(select x.id from public.compras_ciclo x where x.status in ('aberto', 'travado')
        order by (x.status = 'aberto') desc, (select max(k.atualizado_em) from public.compras_cotacao k where k.ciclo_id = x.id) desc nulls last, x.fecha_em, x.id desc limit 1)$r$);
  execute d;
end $$;
