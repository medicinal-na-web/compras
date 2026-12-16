-- Lista enxuta de fornecedores para escolha (só quem entregou no FórmulaCerta nos últimos 3 anos ou cotou no portal)
create or replace function public.compras_fornecedores_lista()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.compras_exige(array['admin', 'comprador']);
  return coalesce((
    select jsonb_agg(jsonb_build_object('cnpj', x.cnpj, 'nome', coalesce(f.fantasia, f.razao, x.cnpj), 'itens', x.itens, 'entregas', x.entregas)
                     order by coalesce(f.fantasia, f.razao, x.cnpj))
      from (select cnpj, count(distinct cdpro) itens, sum(lotes) entregas
              from (select cdfnr cnpj, cdpro, lotes from public.compras_fornecedor_item
                    union all select cnpj, cdpro, 0 from public.compras_cotacao where preco is not null) u
             group by cnpj) x
      left join public.compras_fornecedor f on f.cnpj = x.cnpj), '[]'::jsonb);
end $$;
revoke all on function public.compras_fornecedores_lista() from public, anon;
grant execute on function public.compras_fornecedores_lista() to authenticated;
