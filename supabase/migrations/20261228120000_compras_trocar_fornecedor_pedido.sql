-- Trocar o fornecedor de um item que está em pedido fechado: reabre o pedido de quem tinha o item
-- (e o do novo fornecedor, se também estiver fechado) e faz a escolha, numa transação só.
-- Ao fechar de novo sem nenhuma mudança, o fornecedor não recebe e-mail repetido (status 'dispensado').
alter table public.compras_email drop constraint compras_email_status_check;
alter table public.compras_email add constraint compras_email_status_check
  check (status = any (array['pendente', 'enviado', 'sem_destinatario', 'erro', 'dispensado']));

create or replace function public.compras_negociacao_trocar(p_ciclo integer, p_cdpro integer, p_cnpj text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; de text; reab text[] := '{}';
begin
  a := public.compras_exige(array['admin', 'comprador']);
  select cnpj into de from public.compras_ciclo_pedido
   where ciclo_id = p_ciclo and itens @> jsonb_build_array(jsonb_build_object('cdpro', p_cdpro));
  if de is not null and de is not distinct from p_cnpj then
    raise exception 'Este item já está no pedido desse fornecedor' using errcode = '22023';
  end if;
  if p_cnpj is not null and not exists (select 1 from public.compras_cotacao where ciclo_id = p_ciclo and cdpro = p_cdpro and cnpj = p_cnpj and preco is not null) then
    raise exception 'Esse fornecedor não cotou o item' using errcode = '22023';
  end if;
  if de is not null then
    perform public.compras_negociacao_reabrir_pedido(p_ciclo, de); reab := reab || de;
  end if;
  if p_cnpj is not null and exists (select 1 from public.compras_ciclo_pedido where ciclo_id = p_ciclo and cnpj = p_cnpj) then
    perform public.compras_negociacao_reabrir_pedido(p_ciclo, p_cnpj); reab := reab || p_cnpj;
  end if;
  perform public.compras_negociacao_escolher(p_ciclo, p_cdpro, p_cnpj);
  return jsonb_build_object('reabertos', (select coalesce(jsonb_agg(jsonb_build_object('cnpj', r,
           'fornecedor', coalesce((select coalesce(fantasia, razao) from public.compras_fornecedor where cnpj = r), public.compras_nome_fornecedor(r), r))), '[]'::jsonb)
         from unnest(reab) r));
end $$;
revoke all on function public.compras_negociacao_trocar(integer, integer, text) from public, anon;
grant execute on function public.compras_negociacao_trocar(integer, integer, text) to authenticated;

-- fechar de novo sem mudança: não reenvia ao fornecedor
do $$
declare d text;
  s1 text := $s$    mud := coalesce(mud, 'Nenhum item mudou em relação ao pedido anterior.');$s$;
  s2 text := $s$          case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end)
  returning id into eid;$s$;
  s3 text := $s$                 case when cardinality(para) = 0 then 'fornecedor SEM e-mail cadastrado no portal: avise por outro meio' else array_to_string(para, ', ') end,$s$;
  s4 text := $s$'email', case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end,$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao_fechar_pedido(integer,text)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 or position(s3 in d) = 0 or position(s4 in d) = 0 then
    raise exception 'trecho não encontrado em compras_negociacao_fechar_pedido';
  end if;
  d := replace(d, 'ant public.compras_ciclo_pedido_hist; mud text;', 'ant public.compras_ciclo_pedido_hist; mud text; igual boolean := false;');
  d := replace(d, s1, $r$    igual := mud is null;
$r$ || s1);
  d := replace(d, s2, $r$          case when igual then 'dispensado' when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end)
  returning id into eid;$r$);
  d := replace(d, s3, $r$                 case when igual then 'NÃO reenviado: o pedido fechou de novo sem nenhuma mudança (vale o e-mail anterior)'
                      when cardinality(para) = 0 then 'fornecedor SEM e-mail cadastrado no portal: avise por outro meio' else array_to_string(para, ', ') end,$r$);
  d := replace(d, s4, $r$'email', case when igual then 'dispensado' when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end,$r$);
  execute d;
end $$;
