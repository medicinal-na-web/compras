-- Ofertas entre farmácias parceiras.
--  * Perfil novo 'parceira' em compras_acesso: o nome do acesso é o nome da farmácia (obrigatório).
--  * A farmácia publica o que quer vender às demais: produto (texto livre, sem ligação com o cadastro
--    do FórmulaCerta), unidade, quantidade, validade, valor por unidade e observação.
--  * Todas as farmácias (parceiras e a Medicinal, por admin e comprador) veem as ofertas ativas e
--    dentro da validade das outras, com o e-mail de quem publicou para contato.
--  * A parceira só enxerga as ofertas: nada da lista de compras, preços de compra ou cotações.

alter table public.compras_acesso drop constraint if exists compras_acesso_papel_check;
alter table public.compras_acesso add constraint compras_acesso_papel_check
  check (papel in ('admin', 'comprador', 'producao', 'fornecedor', 'parceira'));
alter table public.compras_acesso drop constraint if exists compras_acesso_parceira_nome;
alter table public.compras_acesso add constraint compras_acesso_parceira_nome
  check (papel <> 'parceira' or coalesce(btrim(nome), '') <> '');

create table if not exists public.compras_oferta (
  id            bigint generated always as identity primary key,
  farmacia      text not null,
  email         text not null,
  produto       text not null check (btrim(produto) <> ''),
  unidade       text,
  quantidade    numeric not null check (quantidade > 0),
  validade      date not null,
  preco         numeric not null check (preco > 0),
  observacao    text,
  ativo         boolean not null default true,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  encerrado_em  timestamptz
);
create index if not exists compras_oferta_ativas on public.compras_oferta (validade) where ativo;
comment on table public.compras_oferta is
  'Ofertas de produtos entre farmácias parceiras (texto livre, sem ligação com o cadastro). farmacia = nome do acesso (parceira) ou Medicinal.';

create table if not exists public.compras_oferta_hist (
  id        bigint generated always as identity primary key,
  oferta_id bigint not null,
  acao      text not null,
  dados     jsonb,
  feito_por text not null,
  feito_em  timestamptz not null default now()
);
comment on table public.compras_oferta_hist is 'Append-only: publicação, alteração e encerramento de ofertas.';

-- farmácia de quem está logado: a parceira pelo nome do acesso; admin e comprador são a Medicinal
create or replace function public.compras_minha_farmacia(a public.compras_acesso)
returns text language sql immutable as $$
  select case when a.papel = 'parceira' then btrim(a.nome) else 'Medicinal' end;
$$;

create or replace function public.compras_oferta_salvar(p_id bigint, p_produto text, p_unidade text, p_quantidade numeric,
                                                        p_validade date, p_preco numeric, p_observacao text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; f text; o public.compras_oferta;
begin
  a := public.compras_exige(array['admin', 'comprador', 'parceira']);
  f := public.compras_minha_farmacia(a);
  if coalesce(btrim(p_produto), '') = '' then raise exception 'Informe o produto' using errcode = '22023'; end if;
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Informe a quantidade' using errcode = '22023'; end if;
  if p_preco is null or p_preco <= 0 then raise exception 'Informe o valor por unidade' using errcode = '22023'; end if;
  if p_validade is null then raise exception 'Informe a validade' using errcode = '22023'; end if;
  if p_validade < current_date then raise exception 'A validade já passou' using errcode = '22023'; end if;
  if p_id is null then
    insert into public.compras_oferta (farmacia, email, produto, unidade, quantidade, validade, preco, observacao)
    values (f, a.email, upper(btrim(p_produto)), nullif(upper(btrim(coalesce(p_unidade, ''))), ''), p_quantidade, p_validade, p_preco,
            nullif(btrim(coalesce(p_observacao, '')), ''))
    returning * into o;
  else
    update public.compras_oferta set produto = upper(btrim(p_produto)), unidade = nullif(upper(btrim(coalesce(p_unidade, ''))), ''),
      quantidade = p_quantidade, validade = p_validade, preco = p_preco, observacao = nullif(btrim(coalesce(p_observacao, '')), ''),
      ativo = true, encerrado_em = null, atualizado_em = now(), email = a.email
    where id = p_id and farmacia = f
    returning * into o;
    if o.id is null then raise exception 'Oferta % não encontrada entre as da %', p_id, f using errcode = '22023'; end if;
  end if;
  insert into public.compras_oferta_hist (oferta_id, acao, dados, feito_por)
  values (o.id, case when p_id is null then 'publicou' else 'alterou' end, to_jsonb(o), a.email);
  return to_jsonb(o);
end $$;

create or replace function public.compras_oferta_encerrar(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso;
begin
  a := public.compras_exige(array['admin', 'comprador', 'parceira']);
  update public.compras_oferta set ativo = false, encerrado_em = now(), atualizado_em = now()
  where id = p_id and ativo and (farmacia = public.compras_minha_farmacia(a) or a.papel = 'admin');
  if not found then raise exception 'Oferta % não encontrada ou já encerrada', p_id using errcode = '22023'; end if;
  insert into public.compras_oferta_hist (oferta_id, acao, feito_por) values (p_id, 'encerrou', a.email);
end $$;

create or replace function public.compras_ofertas_listar()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.compras_acesso; f text;
begin
  a := public.compras_exige(array['admin', 'comprador', 'parceira']);
  f := public.compras_minha_farmacia(a);
  return jsonb_build_object(
    'farmacia', f,
    'minhas', coalesce((
      select jsonb_agg(to_jsonb(o) || jsonb_build_object('vencida', o.validade < current_date) order by o.ativo desc, o.validade, o.produto)
      from public.compras_oferta o where o.farmacia = f
        and (o.ativo or o.encerrado_em > now() - interval '60 days')), '[]'::jsonb),
    'disponiveis', coalesce((
      select jsonb_agg(jsonb_build_object('id', o.id, 'farmacia', o.farmacia, 'contato', o.email, 'produto', o.produto,
               'unidade', o.unidade, 'quantidade', o.quantidade, 'validade', o.validade, 'preco', o.preco,
               'observacao', o.observacao, 'publicado_em', o.criado_em, 'atualizado_em', o.atualizado_em)
             order by o.produto, o.preco)
      from public.compras_oferta o
      where o.ativo and o.validade >= current_date and o.farmacia <> f), '[]'::jsonb));
end $$;

alter table public.compras_oferta      enable row level security;
alter table public.compras_oferta_hist enable row level security;
revoke all on public.compras_oferta, public.compras_oferta_hist from anon, authenticated;

revoke all on function public.compras_minha_farmacia(public.compras_acesso),
                       public.compras_oferta_salvar(bigint, text, text, numeric, date, numeric, text),
                       public.compras_oferta_encerrar(bigint), public.compras_ofertas_listar()
  from public, anon, authenticated;
grant execute on function public.compras_oferta_salvar(bigint, text, text, numeric, date, numeric, text),
                          public.compras_oferta_encerrar(bigint), public.compras_ofertas_listar()
  to authenticated;
