-- Justificar compra: item com preço escolhido mais de 10% acima do preço de referência
-- (custo do cadastro) exige justificativa antes de fechar o pedido.
-- Listas 1 e 2: termo de ciência + texto. Demais listas: só texto.
create table if not exists public.compras_ciclo_justificativa (
  id bigserial primary key,
  ciclo_id integer not null references public.compras_ciclo(id),
  cdpro integer not null,
  cnpj text not null,
  preco numeric not null,
  preco_ref numeric,
  lista integer,
  ciente boolean not null default false,
  texto text not null,
  feito_por text not null,
  feito_em timestamptz not null default now()
);
create index if not exists compras_ciclo_justificativa_item on public.compras_ciclo_justificativa (ciclo_id, cdpro, feito_em desc);
alter table public.compras_ciclo_justificativa enable row level security;
revoke all on public.compras_ciclo_justificativa from anon, authenticated;

-- compras_negociacao: item ganha 'justificativa' (a última) e 'justificar' (pendente)
do $$
declare d text; s text := $s$order by h.feito_em desc limit 1))$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao(integer)'::regprocedure);
  if position(s in d) = 0 then raise exception 'trecho não encontrado em compras_negociacao'; end if;
  d := replace(d, s, $r$order by h.feito_em desc limit 1),
          'justificativa', (select jsonb_build_object('cnpj', j.cnpj, 'preco', j.preco, 'ciente', j.ciente, 'texto', j.texto, 'por', j.feito_por, 'em', j.feito_em)
                              from public.compras_ciclo_justificativa j where j.ciclo_id = c.id and j.cdpro = item.cdpro
                             order by j.feito_em desc limit 1),
          'justificar', coalesce(preco_ref > 0 and (escolhido ->> 'preco')::numeric > preco_ref * 1.10
                                 and not exists (select 1 from public.compras_ciclo_justificativa j
                                                  where j.ciclo_id = c.id and j.cdpro = item.cdpro and j.cnpj = escolhido ->> 'cnpj'
                                                    and j.preco >= (escolhido ->> 'preco')::numeric), false))$r$);
  execute d;
end $$;

create or replace function public.compras_negociacao_justificar(p_ciclo integer, p_cdpro integer, p_ciente boolean, p_texto text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.compras_acesso; i jsonb; pr numeric; ref numeric; lst integer;
begin
  a := public.compras_exige(array['admin', 'comprador']);
  select x into i from jsonb_array_elements(public.compras_negociacao(p_ciclo) -> 'itens') x where (x ->> 'cdpro')::int = p_cdpro;
  if i is null then raise exception 'Item % não está no ciclo %', p_cdpro, p_ciclo using errcode = '22023'; end if;
  if i -> 'escolhido' is null or jsonb_typeof(i -> 'escolhido') = 'null' then raise exception 'O item não tem fornecedor escolhido' using errcode = '22023'; end if;
  pr := (i -> 'escolhido' ->> 'preco')::numeric; ref := (i ->> 'preco_ref')::numeric; lst := (i ->> 'lista')::int;
  if not (ref > 0 and pr > ref * 1.10) then raise exception 'O preço escolhido não passa de 10%% acima da referência: não precisa justificar' using errcode = '22023'; end if;
  if lst in (1, 2) and not coalesce(p_ciente, false) then
    raise exception 'Produto lista %: marque o termo de ciência da responsabilidade para justificar', lst using errcode = '22023';
  end if;
  if length(trim(coalesce(p_texto, ''))) < 10 then raise exception 'Escreva a justificativa (mínimo de 10 caracteres)' using errcode = '22023'; end if;
  insert into public.compras_ciclo_justificativa (ciclo_id, cdpro, cnpj, preco, preco_ref, lista, ciente, texto, feito_por)
  values (p_ciclo, p_cdpro, i -> 'escolhido' ->> 'cnpj', pr, ref, lst, coalesce(p_ciente, false) and lst in (1, 2), trim(p_texto), a.email);
  return jsonb_build_object('ok', true, 'aumento', round((pr / ref - 1) * 100, 1));
end $$;
revoke all on function public.compras_negociacao_justificar(integer, integer, boolean, text) from public, anon;
grant execute on function public.compras_negociacao_justificar(integer, integer, boolean, text) to authenticated;

-- fechar pedido: bloqueia se houver item do fornecedor com justificativa pendente
do $$
declare d text; s1 text := 'lista text;'; s2 text := $s$if its is null then raise exception 'Esse fornecedor não ganhou nenhum item neste ciclo' using errcode = '22023'; end if;$s$;
begin
  d := pg_get_functiondef('public.compras_negociacao_fechar_pedido(integer,text)'::regprocedure);
  if position(s1 in d) = 0 or position(s2 in d) = 0 then raise exception 'trecho não encontrado em compras_negociacao_fechar_pedido'; end if;
  d := replace(d, s1, 'lista text; pend text;');
  d := replace(d, s2, s2 || $r$
  select string_agg(i ->> 'descr', ', ' order by i ->> 'descr') into pend
  from jsonb_array_elements(n -> 'itens') i
  where i -> 'escolhido' ->> 'cnpj' = p_cnpj and i ->> 'pedido_fechado' is null and coalesce((i ->> 'justificar')::boolean, false);
  if pend is not null then
    raise exception 'Justifique a compra antes de fechar o pedido (preço mais de 10%% acima da referência): %', pend using errcode = '22023';
  end if;$r$);
  execute d;
end $$;
