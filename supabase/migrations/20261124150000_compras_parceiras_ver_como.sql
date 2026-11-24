-- "Ver a tela como" uma farmácia parceira (só administrador, somente leitura), para demonstração.
-- O conteúdo da tela de ofertas e dos pontos passa a ser montado por funções internas parametrizadas
-- pela farmácia; compras_ofertas_listar e compras_pontos continuam com a mesma saída para quem está logado.

create or replace function public.compras_ofertas_de(f text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'farmacia', f,
    'minhas', coalesce((
      select jsonb_agg(to_jsonb(o) || jsonb_build_object('vencida', o.validade < current_date,
               'interesses', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'farmacia', i.farmacia, 'email', i.email, 'quantidade', i.quantidade,
                                                                           'mensagem', i.mensagem, 'criado_em', i.criado_em, 'status', i.status,
                                                                           'qtd_vendida', i.qtd_vendida, 'valor_venda', i.valor_venda) order by i.status = 'pendente' desc, i.criado_em desc)
                                       from public.compras_oferta_interesse i where i.oferta_id = o.id), '[]'::jsonb))
             order by o.ativo desc, o.validade, o.produto)
      from public.compras_oferta o where o.farmacia = f
        and (o.ativo or o.encerrado_em > now() - interval '60 days')), '[]'::jsonb),
    'disponiveis', coalesce((
      select jsonb_agg(jsonb_build_object('id', o.id, 'farmacia', o.farmacia, 'contato', o.email, 'produto', o.produto,
               'unidade', o.unidade, 'quantidade', o.quantidade, 'validade', o.validade, 'preco', o.preco,
               'observacao', o.observacao, 'publicado_em', o.criado_em, 'atualizado_em', o.atualizado_em,
               'meu_interesse', (select jsonb_build_object('quantidade', i.quantidade, 'criado_em', i.criado_em)
                                 from public.compras_oferta_interesse i where i.oferta_id = o.id and i.farmacia = f
                                 order by i.criado_em desc limit 1))
             order by o.produto, o.preco)
      from public.compras_oferta o
      where o.ativo and o.validade >= current_date and o.farmacia <> f), '[]'::jsonb),
    'enviadas', coalesce((
      select jsonb_agg(jsonb_build_object('produto', o.produto, 'farmacia', o.farmacia, 'contato', o.email, 'unidade', o.unidade,
               'quantidade', i.quantidade, 'preco', o.preco, 'criado_em', i.criado_em,
               'email_status', (select e.status from public.compras_email e where e.id = i.email_id),
               'oferta_ativa', o.ativo and o.validade >= current_date, 'status', i.status, 'valor_venda', i.valor_venda) order by i.criado_em desc)
      from public.compras_oferta_interesse i join public.compras_oferta o on o.id = i.oferta_id
      where i.farmacia = f and i.criado_em > now() - interval '90 days'), '[]'::jsonb));
$$;

create or replace function public.compras_pontos_de(f text)
returns jsonb language sql stable security definer set search_path = public as $$
  with mov as (
    select o.farmacia, 'venda' tipo, i.valor_venda valor, i.concluido_em em from public.compras_oferta_interesse i join public.compras_oferta o on o.id = i.oferta_id where i.status = 'vendida'
    union all
    select i.farmacia, 'compra', i.valor_venda, i.concluido_em from public.compras_oferta_interesse i where i.status = 'vendida'
  ), farm as (
    select distinct btrim(nome) farmacia from public.compras_acesso where papel = 'parceira' and ativo
    union select 'Medicinal'
    union select farmacia from mov
  ), tot as (
    select fa.farmacia,
           coalesce(sum(m.valor) filter (where m.tipo = 'venda'), 0) vendido,
           coalesce(sum(m.valor) filter (where m.tipo = 'compra'), 0) comprado,
           floor(coalesce(sum(m.valor), 0) / 100)::integer pontos,
           floor(coalesce(sum(m.valor) filter (where m.em >= date_trunc('month', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo'), 0) / 100)::integer pontos_mes,
           count(m.*) filter (where m.tipo = 'venda') vendas, count(m.*) filter (where m.tipo = 'compra') compras
    from farm fa left join mov m on m.farmacia = fa.farmacia group by fa.farmacia
  ), rk as (
    select t.*, rank() over (order by pontos desc, vendido + comprado desc) pos, rank() over (order by pontos_mes desc) pos_mes from tot t
  )
  select jsonb_build_object(
    'farmacia', f,
    'eu', (select to_jsonb(r) || public.compras_nivel(r.pontos) || jsonb_build_object('movimentado', r.vendido + r.comprado,
                  'para_proximo_ponto', round(100 - mod(r.vendido + r.comprado, 100), 2)) from rk r where r.farmacia = f),
    'ranking', coalesce((select jsonb_agg(to_jsonb(r) || public.compras_nivel(r.pontos) order by r.pos, r.farmacia) from (select * from rk order by pos limit 20) r), '[]'::jsonb),
    'ranking_mes', coalesce((select jsonb_agg(jsonb_build_object('farmacia', r.farmacia, 'pontos_mes', r.pontos_mes, 'pos_mes', r.pos_mes) order by r.pos_mes, r.farmacia)
                             from (select * from rk where pontos_mes > 0 order by pos_mes limit 10) r), '[]'::jsonb));
$$;

create or replace function public.compras_ofertas_listar()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  return public.compras_ofertas_de(public.compras_minha_farmacia(public.compras_exige(array['admin', 'comprador', 'parceira'])));
end $$;

create or replace function public.compras_pontos()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  return public.compras_pontos_de(public.compras_minha_farmacia(public.compras_exige(array['admin', 'comprador', 'parceira'])));
end $$;

-- farmácias que o administrador pode visualizar
create or replace function public.compras_farmacias_listar()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.compras_exige(array['admin']);
  return coalesce((select jsonb_agg(jsonb_build_object('farmacia', x.farmacia, 'ativa', x.ativa,
                    'ofertas', (select count(*) from public.compras_oferta o where o.farmacia = x.farmacia and o.ativo)) order by x.farmacia)
    from (select btrim(nome) farmacia, bool_or(ativo) ativa from public.compras_acesso where papel = 'parceira' group by 1
          union select farmacia, true from public.compras_oferta where farmacia <> 'Medicinal'
            and farmacia not in (select btrim(nome) from public.compras_acesso where papel = 'parceira')) x), '[]'::jsonb);
end $$;

-- a tela de uma farmácia, para o administrador (somente leitura)
create or replace function public.compras_ofertas_ver_como(p_farmacia text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.compras_exige(array['admin']);
  return jsonb_build_object('ofertas', public.compras_ofertas_de(btrim(p_farmacia)), 'pontos', public.compras_pontos_de(btrim(p_farmacia)));
end $$;

revoke all on function public.compras_ofertas_de(text), public.compras_pontos_de(text),
                       public.compras_ofertas_listar(), public.compras_pontos(),
                       public.compras_farmacias_listar(), public.compras_ofertas_ver_como(text)
  from public, anon, authenticated;
grant execute on function public.compras_ofertas_listar(), public.compras_pontos(),
                          public.compras_farmacias_listar(), public.compras_ofertas_ver_como(text)
  to authenticated;
