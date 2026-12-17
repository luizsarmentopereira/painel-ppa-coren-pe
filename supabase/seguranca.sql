-- =============================================================================
-- Endurecimento de segurança do Supabase — Painel PPA 2025/2027 COREN-PE
-- Rodar no SQL Editor do Supabase, UMA PARTE POR VEZ, na ordem.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- PARTE 0 — DIAGNÓSTICO (só leitura, não altera nada)
-- Rode e guarde o resultado: ele mostra se as partes seguintes são seguras.
-- -----------------------------------------------------------------------------

-- 0.1  RLS (segurança por linha) está ligada em cada tabela?
select relname as tabela, relrowsecurity as rls_ligada
from pg_class
where relnamespace = 'public'::regnamespace
  and relname in ('ppa_initiatives','gestor_photos','ppa_snapshots','ppa_fmea_overrides','ppa_gestores');

-- 0.2  Quais permissões de escrita o público (anon) e usuários logados têm direto nas tabelas?
--      O ideal é NENHUMA linha com INSERT/UPDATE/DELETE/TRUNCATE.
select table_name, grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and grantee in ('anon','authenticated')
  and privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE')
  and table_name in ('ppa_initiatives','gestor_photos','ppa_snapshots','ppa_fmea_overrides','ppa_gestores')
order by 1,2,3;

-- 0.3  Políticas de RLS existentes
select tablename, policyname, cmd, roles, qual, with_check
from pg_policies where schemaname = 'public' order by 1,2;

-- 0.4  Funções admin_*: precisam ser SECURITY DEFINER (secdef = true) para a Parte 3 não quebrar nada.
select p.proname as funcao, p.prosecdef as secdef, pg_get_function_identity_arguments(p.oid) as args
from pg_proc p
where p.pronamespace = 'public'::regnamespace and p.proname like 'admin\_%'
order by 1;


-- -----------------------------------------------------------------------------
-- PARTE 1 — PIN guardado com hash, fora do alcance da API, com limite de tentativas
-- O PIN antigo ('2026') ficou público no código da página: escolha um NOVO PIN,
-- longo (ex.: 10+ caracteres misturando letras e números).
-- -----------------------------------------------------------------------------

create extension if not exists pgcrypto with schema extensions;

-- Esquema "private" não é exposto pela API do Supabase
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table if not exists private.admin_config (
  id       int primary key default 1 check (id = 1),
  pin_hash text not null
);

create table if not exists private.pin_attempts (
  at timestamptz not null default now(),
  ok boolean    not null
);
create index if not exists pin_attempts_at_idx on private.pin_attempts (at);

-- >>> TROQUE 'COLOQUE_AQUI_O_NOVO_PIN' pelo novo PIN antes de rodar <<<
insert into private.admin_config (id, pin_hash)
values (1, extensions.crypt('COLOQUE_AQUI_O_NOVO_PIN', extensions.gen_salt('bf', 10)))
on conflict (id) do update set pin_hash = excluded.pin_hash;

-- Confere o PIN. Depois de 10 erros em 15 minutos, recusa tudo por 15 minutos.
create or replace function private.pin_ok(p_pin text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash  text;
  v_fails int;
  v_ok    boolean;
begin
  select count(*) into v_fails
  from private.pin_attempts
  where not ok and at > now() - interval '15 minutes';

  if v_fails >= 10 then
    raise exception 'Muitas tentativas de PIN. Aguarde 15 minutos.';
  end if;

  select pin_hash into v_hash from private.admin_config where id = 1;
  v_ok := v_hash is not null and p_pin is not null
          and v_hash = extensions.crypt(p_pin, v_hash);

  insert into private.pin_attempts (ok) values (v_ok);
  delete from private.pin_attempts where at < now() - interval '1 day';
  return v_ok;
end;
$$;
revoke all on function private.pin_ok(text) from public, anon, authenticated;

-- Função que o painel chama ao entrar no modo admin
create or replace function public.admin_check_pin(p_pin text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  return private.pin_ok(p_pin);
end;
$$;
revoke all on function public.admin_check_pin(text) from public;
grant execute on function public.admin_check_pin(text) to anon, authenticated;


-- -----------------------------------------------------------------------------
-- PARTE 2 — Fazer TODAS as funções admin_* usarem o PIN novo
-- Para cada função listada em 0.4: abra em Database > Functions, ache a linha que
-- compara o PIN (algo como  if p_pin <> '2026' then raise exception ...)  e troque por:
--
--     if not private.pin_ok(p_pin) then
--       raise exception 'PIN inválido';
--     end if;
--
-- Enquanto alguma função ainda comparar com '2026', o PIN antigo continua valendo nela.
-- -----------------------------------------------------------------------------


-- -----------------------------------------------------------------------------
-- PARTE 3 — Leitura pública, escrita só pelas funções admin_* (que conferem o PIN)
-- SÓ RODE se na consulta 0.4 todas as funções admin_* aparecem com secdef = true.
-- Se alguma aparecer com false, me mande o resultado antes.
-- -----------------------------------------------------------------------------

do $$
declare t text;
begin
  foreach t in array array['ppa_initiatives','gestor_photos','ppa_snapshots','ppa_fmea_overrides','ppa_gestores']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke insert, update, delete, truncate on public.%I from anon, authenticated', t);
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = 'leitura_publica') then
      execute format('create policy leitura_publica on public.%I for select to anon, authenticated using (true)', t);
    end if;
  end loop;
end $$;

-- Depois da Parte 3, rode de novo a consulta 0.2: ela deve voltar vazia.
