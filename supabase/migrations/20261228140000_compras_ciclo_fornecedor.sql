-- Ciclo exclusivo de um fornecedor, gerado pela aba "Por fornecedor": abre direto (status aberto),
-- só esse fornecedor vê (so_cnpj), com os itens e quantidades da sugestão, e envia o convite.
create or replace function public.compras_ciclo_fornecedor(p_cnpj text, p_itens jsonb, p_fecha_em timestamptz)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; cid integer; n integer; para text[]; nome text; lista text; prazo text; st text;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  if p_fecha_em is null or p_fecha_em <= now() + interval '10 minutes' then
    raise exception 'Informe o prazo da cotação (pelo menos 10 minutos a partir de agora)' using errcode = '22023';
  end if;
  if coalesce(p_cnpj, '') = '' then raise exception 'Escolha o fornecedor' using errcode = '22023'; end if;
  if jsonb_typeof(p_itens) is distinct from 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Nenhum item para cotar' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(p_itens) x
              where not exists (select 1 from public.compras_produto p where p.cdpro = (x ->> 'cdpro')::int)
                 or coalesce((x ->> 'quantidade')::numeric, 0) <= 0) then
    raise exception 'Há item sem cadastro ou com quantidade zerada' using errcode = '22023';
  end if;

  insert into public.compras_ciclo (status, criado_por, aberto_em, aberto_por, fecha_em, so_cnpj)
  values ('aberto', a.email, now(), a.email, p_fecha_em, array[p_cnpj]) returning id into cid;
  insert into public.compras_ciclo_item (ciclo_id, cdpro, incluido_por, quantidade)
  select cid, x.cd, a.email, max(x.q) from (select (e ->> 'cdpro')::int cd, (e ->> 'quantidade')::numeric q from jsonb_array_elements(p_itens) e) x
  group by x.cd;
  get diagnostics n = row_count;

  select coalesce(array_agg(email order by email), '{}') into para
  from public.compras_acesso where papel = 'fornecedor' and ativo and cdfnr = p_cnpj;
  nome := coalesce((select coalesce(fantasia, razao) from public.compras_fornecedor where cnpj = p_cnpj), public.compras_nome_fornecedor(p_cnpj));
  prazo := to_char(p_fecha_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY "às" HH24:MI');
  select string_agg(format('- %s: %s %s', btrim(regexp_replace(d.descr, '\*', '', 'g')), public.compras_num_br(i.quantidade, null), coalesce(d.unida, '')),
                    E'\n' order by btrim(regexp_replace(d.descr, '\*', '', 'g')))
    into lista
  from public.compras_ciclo_item i cross join lateral public.compras_item_descr(i.cdpro, cid) d where i.ciclo_id = cid;
  st := case when cardinality(para) = 0 then 'sem_destinatario' else 'pendente' end;
  insert into public.compras_email (ciclo_id, tipo, cnpj, para, assunto, corpo, itens, status)
  values (cid, 'convite', p_cnpj, para,
          format('Medicinal: cotação exclusiva para você · ciclo %s (%s %s) até %s', cid, n, case when n = 1 then 'item' else 'itens' end, prazo),
          format(E'Olá, %s.\n\nA Medicinal abriu uma cotação só para você (ciclo %s), com %s %s:\n\n%s\n\n'
                 || E'Prazo: até %s (horário de Brasília). Depois disso a cotação fecha e não aceita mais preços nem alterações.\n\n'
                 || E'Acesse o Portal de Compras para informar seus preços:\nhttps://portalcompras.medicinalnaweb.com.br\n\nEquipe de Compras · Medicinal',
                 coalesce(nome, 'fornecedor'), cid, n, case when n = 1 then 'item' else 'itens' end, lista, prazo),
          (select array_agg(cdpro order by cdpro) from public.compras_ciclo_item where ciclo_id = cid), st);
  return jsonb_build_object('ciclo', cid, 'itens', n, 'fecha_em', p_fecha_em, 'fornecedor', nome, 'email', st, 'para', para);
end $$;
revoke all on function public.compras_ciclo_fornecedor(text, jsonb, timestamptz) from public, anon;
grant execute on function public.compras_ciclo_fornecedor(text, jsonb, timestamptz) to authenticated;

-- Negociação: lista de ciclos e ciclo atual dizem se é exclusivo e de quem
do $$
declare d text;
  s1 text := $s$'itens', (select count(*) from public.compras_ciclo_item i where i.ciclo_id = x.id and i.retirado_em is null))$s$;
  s2 text := $s$'fechado_para_fornecedor', c.fecha_em is not null and c.fecha_em <= now()),$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em compras_negociacao'; end if;
  d := replace(d, s1, $r$'itens', (select count(*) from public.compras_ciclo_item i where i.ciclo_id = x.id and i.retirado_em is null),
                   'exclusivo', (select string_agg(coalesce(public.compras_nome_fornecedor(s), s), ', ') from unnest(x.so_cnpj) s))$r$);
  d := replace(d, s2, $r$'fechado_para_fornecedor', c.fecha_em is not null and c.fecha_em <= now(),
                                  'exclusivo', (select string_agg(coalesce(public.compras_nome_fornecedor(s), s), ', ') from unnest(c.so_cnpj) s)),$r$);
  execute d;
end $$;
