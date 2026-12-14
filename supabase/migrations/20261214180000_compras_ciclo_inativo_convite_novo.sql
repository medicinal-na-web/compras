-- 1) Ciclo "inativo": tira um ciclo (ex.: de teste) de todas as telas, para fornecedores e internos.
--    Fornecedores já só veem/cotam ciclos 'aberto'; aqui a Negociação e a lista de ciclos passam a ignorar os inativos.
alter table public.compras_ciclo drop constraint compras_ciclo_status_check;
alter table public.compras_ciclo add constraint compras_ciclo_status_check
  check (status = any (array['montagem', 'aberto', 'travado', 'inativo']));
alter table public.compras_ciclo add column if not exists inativado_em timestamptz, add column if not exists inativado_por text;

create or replace function public.compras_ciclos_listar()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
begin
  perform public.compras_exige(array['admin', 'comprador']);
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', c.id, 'status', c.status, 'criado_em', c.criado_em, 'aberto_em', c.aberto_em, 'travado_em', c.travado_em, 'fecha_em', c.fecha_em,
      'itens', (select count(*) from public.compras_ciclo_item i where i.ciclo_id = c.id and i.retirado_em is null))
    order by c.id desc) from public.compras_ciclo c where c.status <> 'inativo'), '[]'::jsonb);
end $function$;

do $$
declare d text := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
begin
  d := replace(d, $x$where status <> 'montagem' order by$x$, $x$where status in ('aberto', 'travado') order by$x$);
  d := replace(d, $x$where x.status <> 'montagem'$x$, $x$where x.status in ('aberto', 'travado')$x$);
  if d not like $x$%where status in ('aberto', 'travado') order by%$x$ or d not like $x$%where x.status in ('aberto', 'travado')%$x$ then
    raise exception 'compras_negociacao: trecho esperado não encontrado';
  end if;
  execute d;
end $$;

-- 2) Fornecedor cadastrado depois do lançamento: recebe o convite dos ciclos abertos
--    (só se a empresa ainda não recebeu convite naquele ciclo).
create or replace function public.compras_trg_convite_novo_fornecedor()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare c record; its integer[];
begin
  if new.papel <> 'fornecedor' or not new.ativo or new.cdfnr is null then return new; end if;
  for c in select id from public.compras_ciclo
           where status = 'aberto' and fecha_em > now() and (so_cnpj is null or new.cdfnr = any (so_cnpj)) loop
    continue when exists (select 1 from public.compras_email e where e.ciclo_id = c.id and e.tipo = 'convite'
                          and e.cnpj = new.cdfnr and e.status in ('pendente', 'enviado'));
    select coalesce(array_agg(i.cdpro order by i.cdpro), '{}') into its
    from public.compras_ciclo_item i join public.compras_produto_fornecedor pf on pf.cdpro = i.cdpro and pf.cdfnr = new.cdfnr
    where i.ciclo_id = c.id and i.retirado_em is null;
    perform public.compras_enfileirar(c.id, 'convite', new.cdfnr, its);
  end loop;
  return new;
end $function$;
revoke all on function public.compras_trg_convite_novo_fornecedor() from public, anon, authenticated;

drop trigger if exists compras_trg_convite_novo_fornecedor on public.compras_acesso;
create trigger compras_trg_convite_novo_fornecedor
  after insert or update of ativo, cdfnr, papel on public.compras_acesso
  for each row execute function public.compras_trg_convite_novo_fornecedor();

-- 3) Ciclo de teste 4 (só fornecedores teste) fica inativo.
update public.compras_ciclo set status = 'inativo', inativado_em = now(), inativado_por = 'ricardo@atendimentomedicinal.net'
where id = 4 and so_cnpj is not null;
