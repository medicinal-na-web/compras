-- Tela do fornecedor: cada item informa se o ciclo aceita redução livre (sem o mínimo de 5%).
do $$
declare d text; s text := $s$'ciclo', c.id, 'fecha_em', c.fecha_em, 'fechada', c.fecha_em <= now(),$s$;
begin
  d := pg_get_functiondef('public.compras_cotacao_listar(boolean)'::regprocedure);
  if (length(d) - length(replace(d, s, ''))) / length(s) <> 1 then raise exception 'trecho não encontrado'; end if;
  d := replace(d, s, $r$'ciclo', c.id, 'fecha_em', c.fecha_em, 'fechada', c.fecha_em <= now(), 'reducao_livre', c.reducao_livre,$r$);
  execute d;
end $$;
