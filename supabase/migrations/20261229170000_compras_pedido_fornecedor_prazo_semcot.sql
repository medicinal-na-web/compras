-- Itens "sem cotação": só os que não têm preço em NENHUM ciclo aberto/travado; e viram opção (p_sem_cot).
do $$
declare d text;
  s1 text := $s$p_valor numeric default null, p_outros boolean default false)$s$;
  s1b text := $s$p_valor numeric DEFAULT NULL::numeric, p_outros boolean DEFAULT false)$s$;
  s2 text := $s$      and not exists (select 1 from public.compras_cotacao k where k.ciclo_id = i.ciclo_id and k.cdpro = i.cdpro and k.preco is not null)$s$;
  s3 text := $s$select cdpro from hist union select cdpro from sem_cot$s$;
begin
  d := pg_get_functiondef('public.compras_pedido_fornecedor_prazo(text,integer,integer,numeric,boolean)'::regprocedure);
  if position(s1b in d) = 0 or position(s2 in d) = 0 or position(s3 in d) = 0 then raise exception 'trecho não encontrado'; end if;
  d := replace(d, s1b, $r$p_valor numeric DEFAULT NULL::numeric, p_outros boolean DEFAULT false, p_sem_cot boolean DEFAULT true)$r$);
  d := replace(d, s2, $r$      and p_sem_cot
      and not exists (select 1 from public.compras_cotacao k join public.compras_ciclo c2 on c2.id = k.ciclo_id
                       where k.cdpro = i.cdpro and k.preco is not null and c2.status in ('aberto', 'travado'))$r$);
  d := replace(d, '''outros'', p_outros,', '''outros'', p_outros, ''sem_cot'', p_sem_cot,');
  execute d;
end $$;
drop function public.compras_pedido_fornecedor_prazo(text, integer, integer, numeric, boolean);
revoke all on function public.compras_pedido_fornecedor_prazo(text, integer, integer, numeric, boolean, boolean) from public, anon;
grant execute on function public.compras_pedido_fornecedor_prazo(text, integer, integer, numeric, boolean, boolean) to authenticated;
