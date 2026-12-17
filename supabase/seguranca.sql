-- =============================================================================
-- Segurança do Supabase — Painel PPA 2025/2027 COREN-PE
--
-- Como usar: SQL Editor do Supabase > New query > cole TUDO > troque o PIN na
-- linha marcada > Run. Roda numa transação única: se der qualquer erro, nada
-- é alterado.
--
-- Depois de rodar: APAGUE esta consulta da lista PRIVATE do SQL Editor
-- (ela fica salva automaticamente e conteria o PIN novo).
-- Nunca grave o PIN real neste arquivo do repositório; se quiser guardar uma
-- cópia preenchida, use o nome seguranca.local.sql (fica fora do Git).
-- =============================================================================

begin;

-- -----------------------------------------------------------------------------
-- 1. PIN guardado com hash, num esquema que a API não expõe
-- -----------------------------------------------------------------------------
create extension if not exists pgcrypto with schema extensions;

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

-- >>> TROQUE pelo PIN novo: 12+ caracteres, letras e números (ex.: formato Xk7pQ2mW9rTa) <<<
insert into private.admin_config (id, pin_hash)
values (1, extensions.crypt('COLOQUE_AQUI_O_NOVO_PIN', extensions.gen_salt('bf', 10)))
on conflict (id) do update set pin_hash = excluded.pin_hash;

-- Trava de segurança: impede rodar o script sem trocar o PIN de exemplo.
-- (O texto de exemplo é montado em pedaços para um "substituir tudo" não alterá-lo.)
do $$
begin
  if exists (select 1 from private.admin_config
             where pin_hash = extensions.crypt('COLOQUE_AQUI' || '_O_NOVO_PIN', pin_hash)) then
    raise exception 'O PIN de exemplo não foi trocado na linha "values (1, ...". Nada foi alterado.';
  end if;
end $$;

-- Confere o PIN. Com 10 erros em 15 minutos (registrados pela tela de entrada
-- do modo admin), recusa tudo por 15 minutos.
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

-- Usada pelo painel na tela de entrada do modo admin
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
-- 2. Todas as funções admin_* passam a usar o PIN novo
--    (todas chamam public._ppa_check_pin; basta trocar essa função)
-- -----------------------------------------------------------------------------
do $$
declare
  rt text := pg_get_function_result('public._ppa_check_pin(text)'::regprocedure);
  body text := $b$
    begin
      if not private.pin_ok(p_pin) then
        raise exception 'PIN inválido';
      end if;
      %s
    end
  $b$;
begin
  if rt = 'void' then
    execute format('create or replace function public._ppa_check_pin(p_pin text) returns void '
                || 'language plpgsql security definer set search_path = '''' as %L',
                   format(body, ''));
  elsif rt = 'boolean' then
    execute format('create or replace function public._ppa_check_pin(p_pin text) returns boolean '
                || 'language plpgsql security definer set search_path = '''' as %L',
                   format(body, 'return true;'));
  else
    raise exception '_ppa_check_pin retorna %, tipo não previsto: nada foi alterado.', rt;
  end if;
end $$;

-- Só as funções admin_* (que rodam como dono) podem chamá-la; a API não
revoke all on function public._ppa_check_pin(text) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2b. As 4 funções que tinham o PIN '2026' escrito no código passam a usar a
--     checagem central (public._ppa_check_pin) e ganham search_path fixo.
--     O comportamento de cada uma continua igual.
create or replace function public.admin_upsert_initiative(
    p_pin text, p_id bigint default null::bigint, p_eixo text default ''::text, p_objetivo text default ''::text,
    p_numero text default ''::text, p_iniciativa text default ''::text, p_gestor text default ''::text,
    p_gestor_original text default ''::text, p_area text default ''::text, p_sei text default '-'::text,
    p_pad text default '-'::text, p_portaria text default '?'::text, p_status text default 'NÃO INICIADA'::text)
returns bigint
language plpgsql
security definer
set search_path = public
as $function$
declare
    v_id bigint;
begin
    perform public._ppa_check_pin(p_pin);

    if p_id is not null then
        update ppa_initiatives
        set eixo = p_eixo, objetivo = p_objetivo, numero = p_numero, iniciativa = p_iniciativa,
            gestor = p_gestor, gestor_original = p_gestor_original, area = p_area,
            sei = p_sei, pad = p_pad, portaria = p_portaria, status = p_status
        where id = p_id
        returning id into v_id;
    else
        insert into ppa_initiatives (eixo, objetivo, numero, iniciativa, gestor, gestor_original, area, sei, pad, portaria, status)
        values (p_eixo, p_objetivo, p_numero, p_iniciativa, p_gestor, p_gestor_original, p_area, p_sei, p_pad, p_portaria, p_status)
        returning id into v_id;
    end if;

    return v_id;
end;
$function$;

create or replace function public.admin_delete_initiative(p_pin text, p_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $function$
begin
    perform public._ppa_check_pin(p_pin);
    delete from ppa_initiatives where id = p_id;
end;
$function$;

create or replace function public.admin_upsert_gestor(p_pin text, p_nome text, p_area text default ''::text)
returns void
language plpgsql
security definer
set search_path = public
as $function$
begin
    perform public._ppa_check_pin(p_pin);

    if trim(coalesce(p_nome, '')) = '' then
        raise exception 'Nome do gestor é obrigatório';
    end if;

    insert into ppa_gestores (nome, area)
    values (trim(p_nome), trim(coalesce(p_area, '')))
    on conflict (nome) do update
    set area = case
        when trim(excluded.area) <> '' then trim(excluded.area)
        else ppa_gestores.area
    end;
end;
$function$;

create or replace function public.admin_delete_gestor(p_pin text, p_gestor text, p_novo_gestor text default null::text)
returns void
language plpgsql
security definer
set search_path = public
as $function$
begin
    perform public._ppa_check_pin(p_pin);

    if p_novo_gestor is not null and trim(p_novo_gestor) <> '' then
        update ppa_initiatives
        set gestor = trim(p_novo_gestor),
            gestor_original = trim(p_novo_gestor)
        where gestor = p_gestor;
    else
        delete from ppa_initiatives where gestor = p_gestor;
    end if;

    delete from ppa_gestores where nome = p_gestor;
    delete from gestor_photos where gestor_name = p_gestor;
    delete from ppa_fmea_overrides where item_key like '%\_' || p_gestor;
end;
$function$;

-- -----------------------------------------------------------------------------
-- 3. Tabelas: leitura pública; escrita SOMENTE pelas funções admin_*
--    Inclui as tabelas antigas sem uso (ppa_iniciativas, ppa_gestor_photos):
--    os dados delas NÃO são apagados, só deixam de aceitar escrita.
-- -----------------------------------------------------------------------------
do $$
declare
  t   text;
  pol record;
begin
  foreach t in array array['ppa_initiatives','gestor_photos','ppa_snapshots','ppa_fmea_overrides',
                           'ppa_gestores','ppa_iniciativas','ppa_gestor_photos']
  loop
    if to_regclass('public.' || t) is null then
      continue;
    end if;

    execute format('alter table public.%I enable row level security', t);
    execute format('revoke insert, update, delete, truncate on public.%I from public, anon, authenticated', t);

    -- remove toda política que não seja só de leitura (ex.: "Acesso publico" ALL, "Admin insere PPA")
    for pol in
      select policyname from pg_policies
      where schemaname = 'public' and tablename = t and cmd <> 'SELECT'
    loop
      execute format('drop policy %I on public.%I', pol.policyname, t);
    end loop;

    -- garante a leitura pública nas tabelas que o painel usa
    if t <> 'ppa_iniciativas' and t <> 'ppa_gestor_photos'
       and not exists (select 1 from pg_policies
                       where schemaname = 'public' and tablename = t and cmd = 'SELECT') then
      execute format('create policy leitura_publica on public.%I for select to anon, authenticated using (true)', t);
    end if;
  end loop;
end $$;

commit;

-- -----------------------------------------------------------------------------
-- 4. CONFERÊNCIA (rode depois, numa consulta nova; só leitura)
--    Esperado: nenhuma linha "Escrita"; nenhuma política diferente de SELECT;
--    _ppa_check_pin chamando private.pin_ok.
-- -----------------------------------------------------------------------------
-- select 'Escrita' as tipo, table_name || ' / ' || grantee as item, string_agg(privilege_type, ', ') as detalhe
-- from information_schema.role_table_grants
-- where table_schema = 'public' and grantee in ('anon','authenticated','PUBLIC')
--   and privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE')
-- group by table_name, grantee
-- union all
-- select 'Politica', tablename || ' / ' || policyname, cmd
-- from pg_policies where schemaname = 'public' and cmd <> 'SELECT'
-- union all
-- select 'Checagem PIN', '_ppa_check_pin', replace(pg_get_functiondef('public._ppa_check_pin(text)'::regprocedure), chr(10), ' ');
