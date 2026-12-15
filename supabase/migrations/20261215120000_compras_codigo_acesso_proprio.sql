-- Código de acesso ao portal enviado pelo nosso SMTP (web.token@medicinalnaweb.com.br), não pelo e-mail do Supabase Auth.
-- O código é gravado no mesmo formato que o Supabase Auth usa (recovery_token = sha224(email || código)),
-- então a verificação continua em /auth/v1/verify (type 'email'), validade de 1 hora, uso único.

alter table public.compras_email drop constraint if exists compras_email_tipo_check;
alter table public.compras_email add constraint compras_email_tipo_check
  check (tipo = any (array['convite','inclusao','retirada','interesse','pedido','validade','codigo']));

-- Webhook do n8n que envia o e-mail do código na hora (o envio a cada 10 minutos é a reserva)
create table if not exists public.compras_config (chave text primary key, valor text not null);
alter table public.compras_config enable row level security;
revoke all on public.compras_config from anon, authenticated;

create or replace function public.compras_enviar_codigo(p_email text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  e text := lower(btrim(coalesce(p_email, '')));
  u auth.users;
  cod text; th text; eid bigint; hook text;
begin
  if e = '' or position('@' in e) < 2 then raise exception 'Informe um e-mail válido.' using errcode = '22023'; end if;
  if not exists (select 1 from public.compras_acesso where ativo and email = e) then
    raise exception 'E-mail sem acesso ao Portal de Compras. Fale com o comprador da Medicinal.' using errcode = '42501';
  end if;
  select * into u from auth.users where lower(email) = e limit 1;
  if u.id is null then raise exception 'Seu acesso está sendo preparado. Tente de novo em um minuto.' using errcode = '22023'; end if;
  if u.recovery_sent_at is not null and u.recovery_sent_at > now() - interval '60 seconds' then
    raise exception 'Um código acabou de ser enviado. Aguarde um minuto para pedir outro.' using errcode = '22023';
  end if;

  cod := lpad((('x' || encode(gen_random_bytes(4), 'hex'))::bit(32)::bigint % 1000000)::text, 6, '0');
  th := encode(digest(u.email || cod, 'sha224'), 'hex');
  update auth.users set recovery_token = th, recovery_sent_at = now() where id = u.id;
  insert into auth.one_time_tokens (id, user_id, token_type, token_hash, relates_to, created_at, updated_at)
  values (gen_random_uuid(), u.id, 'recovery_token', th, u.email, now() at time zone 'utc', now() at time zone 'utc')
  on conflict (user_id, token_type) do update set token_hash = excluded.token_hash, relates_to = excluded.relates_to,
    created_at = excluded.created_at, updated_at = excluded.updated_at;

  insert into public.compras_email (tipo, para, assunto, corpo)
  values ('codigo', array[e], 'Seu código de acesso ao Portal de Compras: ' || cod,
    'Olá.' || E'\n\n' ||
    'Seu código de acesso ao Portal de Compras da Medicinal é:' || E'\n\n' ||
    cod || E'\n\n' ||
    'Digite o código na tela de entrada do portal. Ele vale por 1 hora e só pode ser usado uma vez.' || E'\n' ||
    'Se você não pediu este código, ignore este e-mail.' || E'\n\n' ||
    'https://portalcompras.medicinalnaweb.com.br' || E'\n\n' ||
    'Equipe de Compras · Medicinal')
  returning id into eid;

  select valor into hook from public.compras_config where chave = 'webhook_codigo';
  if hook is not null then
    perform net.http_post(url := hook, body := jsonb_build_object('id', eid), headers := '{"Content-Type":"application/json"}'::jsonb);
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.compras_enviar_codigo(text) from public;
grant execute on function public.compras_enviar_codigo(text) to anon, authenticated;

-- Lido só pelo n8n (credencial de serviço): devolve o e-mail de código pendente, recém-criado
create or replace function public.compras_email_codigo(p_id bigint)
returns setof public.compras_email language sql security definer set search_path = public as $$
  select * from public.compras_email
  where id = p_id and tipo = 'codigo' and status = 'pendente' and criado_em > now() - interval '15 minutes';
$$;
revoke all on function public.compras_email_codigo(bigint) from public, anon, authenticated;
grant execute on function public.compras_email_codigo(bigint) to service_role;

-- A fila de 10 em 10 minutos só pega código que o webhook não enviou em 2 minutos, e ignora código vencido
create or replace function public.compras_email_fila(p_limite integer default 50)
returns setof public.compras_email language sql security definer set search_path = public as $$
  select * from public.compras_email
  where status = 'pendente'
    and (tipo <> 'codigo' or criado_em between now() - interval '50 minutes' and now() - interval '2 minutes')
  order by id limit p_limite;
$$;

-- Depois de enviado, o código não fica guardado no texto do e-mail
create or replace function public.compras_email_resultado(p_id bigint, p_ok boolean, p_erro text default null)
returns void language sql security definer set search_path = public as $$
  update public.compras_email
     set status = case when p_ok then 'enviado' else 'erro' end,
         enviado_em = case when p_ok then now() end, erro = case when p_ok then null else left(p_erro, 500) end,
         assunto = case when tipo = 'codigo' then 'Seu código de acesso ao Portal de Compras' else assunto end,
         corpo = case when tipo = 'codigo' then '(código ocultado após o envio)' else corpo end
   where id = p_id;
$$;
