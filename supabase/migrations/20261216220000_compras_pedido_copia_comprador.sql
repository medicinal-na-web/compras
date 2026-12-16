-- Fechar pedido: além do e-mail ao fornecedor, o comprador que fechou recebe uma cópia
-- (tipo 'pedido_copia'), com itens, total e para quem o e-mail do fornecedor foi.
alter table public.compras_email drop constraint compras_email_tipo_check;
alter table public.compras_email add constraint compras_email_tipo_check
  check (tipo = any (array['convite', 'inclusao', 'retirada', 'interesse', 'pedido', 'pedido_copia', 'validade', 'codigo']));

do $$
declare d text;
  s1 text := '  insert into public.compras_ciclo_pedido (ciclo_id, cnpj, fechado_por, itens, total, email_id)';
  s2 text := $s$'para', para);$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao_fechar_pedido(integer,text)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em compras_negociacao_fechar_pedido'; end if;
  d := replace(d, s1, $r$  insert into public.compras_email (ciclo_id, tipo, cnpj, para, assunto, corpo, itens, status)
  values (p_ciclo, 'pedido_copia', p_cnpj, array[a.email],
          format('Cópia: pedido fechado · %s · ciclo %s', nome, p_ciclo),
          format(E'Cópia do fechamento de pedido (portal de compras).\n\nFornecedor: %s (CNPJ %s)\nCiclo: %s\nFechado por: %s em %s\nE-mail ao fornecedor: %s\n\n%s %s:\n\n%s\n\nTotal do pedido: R$ %s\n\nPortal de Compras: https://portalcompras.medicinalnaweb.com.br',
                 nome, p_cnpj, p_ciclo, a.email, to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'),
                 case when cardinality(para) = 0 then 'fornecedor SEM e-mail cadastrado no portal: avise por outro meio' else array_to_string(para, ', ') end,
                 jsonb_array_length(its), case when jsonb_array_length(its) = 1 then 'item' else 'itens' end, lista, public.compras_num_br(tot)),
          (select array_agg((x ->> 'cdpro')::int) from jsonb_array_elements(its) x), 'pendente');

$r$ || s1);
  d := replace(d, s2, $r$'para', para, 'copia', a.email);$r$);
  execute d;
end $$;
