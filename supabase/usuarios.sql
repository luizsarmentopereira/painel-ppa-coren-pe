-- =============================================================================
-- Login por usuário e senha + registro de alterações — Painel PPA COREN-PE
--
-- Pré-requisito: seguranca.sql já aplicado (o PIN atual vira a senha do
-- administrador principal; este script não precisa do PIN, copia o hash).
--
-- Como usar: SQL Editor do Supabase > New query > cole TUDO > Run.
-- Roda numa transação única: se der qualquer erro, nada é alterado.
-- Pode rodar de novo sem perder usuários, senhas nem o histórico.
--
-- O que muda:
--   * o modo admin passa a pedir usuário e senha (o PIN sozinho deixa de valer);
--   * cada pessoa tem o seu acesso; administradores cadastram editores;
--   * toda alteração feita pelo painel fica registrada com quem, quando e o quê.
-- =============================================================================

begin;

-- -----------------------------------------------------------------------------
-- 0. Conferência dos pré-requisitos
-- -----------------------------------------------------------------------------
create extension if not exists pgcrypto with schema extensions;

do $$
begin
  if to_regclass('private.admin_config') is null
     or to_regprocedure('public._ppa_check_pin(text)') is null then
    raise exception 'Rode antes o supabase/seguranca.sql. Nada foi alterado.';
  end if;
  if not exists (select 1 from private.admin_config where id = 1 and pin_hash like '$2%') then
    raise exception 'PIN atual não encontrado em private.admin_config. Nada foi alterado.';
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 1. Tabelas (esquema private: a API não enxerga)
-- -----------------------------------------------------------------------------
create table if not exists private.usuarios (
  id                bigint generated always as identity primary key,
  login             text not null unique
                    check (login ~ '^[a-z0-9]+([._-][a-z0-9]+)*$' and length(login) between 3 and 40),
  nome              text not null check (length(btrim(nome)) between 2 and 120),
  senha_hash        text not null,
  papel             text not null default 'editor' check (papel in ('admin', 'editor')),
  ativo             boolean not null default true,
  trocar_senha      boolean not null default true,
  criado_em         timestamptz not null default now(),
  criado_por        text,
  ultimo_acesso     timestamptz,
  senha_alterada_em timestamptz not null default now()
);

create table if not exists private.sessoes (
  token_hash  text primary key,
  usuario_id  bigint not null references private.usuarios (id) on delete cascade,
  criada_em   timestamptz not null default now(),
  ultimo_uso  timestamptz not null default now(),
  expira_em   timestamptz not null
);
create index if not exists sessoes_usuario_idx on private.sessoes (usuario_id);

create table if not exists private.login_tentativas (
  at    timestamptz not null default now(),
  login text,
  ok    boolean not null
);
create index if not exists login_tentativas_at_idx on private.login_tentativas (at);

create table if not exists private.auditoria (
  id          bigint generated always as identity primary key,
  em          timestamptz not null default now(),
  usuario     text not null,
  nome        text,
  acao        text not null,
  tabela      text,
  registro    text,
  resumo      text,
  alteracoes  jsonb
);
create index if not exists auditoria_em_idx on private.auditoria (em desc);
create index if not exists auditoria_usuario_idx on private.auditoria (usuario);

-- Administrador principal: a senha é o PIN atual (o hash é copiado, o PIN não
-- aparece aqui). Se o usuário já existir, nada muda.
insert into private.usuarios (login, nome, senha_hash, papel, ativo, trocar_senha, criado_por)
select 'luiz.pereira', 'Luiz Pereira', pin_hash, 'admin', true, false, 'instalação'
from private.admin_config where id = 1
on conflict (login) do nothing;

-- -----------------------------------------------------------------------------
-- 2. Funções internas
-- -----------------------------------------------------------------------------
create or replace function private.ppa_token_hash(p_token text)
returns text language sql immutable set search_path = '' as $$
  select encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex')
$$;

-- Senha: 10 a 72 caracteres, com letras e números
create or replace function private.ppa_senha_ok(p_senha text)
returns boolean language sql immutable set search_path = '' as $$
  select p_senha is not null
     and length(p_senha) between 10 and 72
     and p_senha ~ '[A-Za-z]'
     and p_senha ~ '[0-9]'
$$;

create or replace function private.ppa_perfil(p_u private.usuarios)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('login', p_u.login, 'nome', p_u.nome,
                            'papel', p_u.papel, 'trocar_senha', p_u.trocar_senha)
$$;

-- Usuário dono de uma sessão válida (ou linha vazia).
-- Sessão: até 12 h desde o login e até 2 h sem uso.
create or replace function private.ppa_sessao_usuario(p_token text)
returns private.usuarios
language plpgsql security definer set search_path = '' as $$
declare
  v_hash text := private.ppa_token_hash(p_token);
  v_u    private.usuarios;
begin
  if p_token is null or length(p_token) <> 64 then
    return v_u;
  end if;
  select u.* into v_u
  from private.sessoes s
  join private.usuarios u on u.id = s.usuario_id
  where s.token_hash = v_hash
    and s.expira_em > now()
    and s.ultimo_uso > now() - interval '2 hours'
    and u.ativo;
  if v_u.id is not null then
    update private.sessoes set ultimo_uso = now()
    where token_hash = v_hash and ultimo_uso < now() - interval '1 minute';
  end if;
  return v_u;
end;
$$;

-- Confere a sessão e marca quem está alterando (lido pelos gatilhos de auditoria
-- até o fim da transação da chamada).
create or replace function private.ppa_usuario_atual(p_token text, p_exige_senha_nova boolean default true)
returns private.usuarios
language plpgsql security definer set search_path = '' as $$
declare
  v_u private.usuarios := private.ppa_sessao_usuario(p_token);
begin
  if v_u.id is null then
    raise exception 'Sessão expirada ou inválida. Entre novamente.' using errcode = '28000';
  end if;
  if p_exige_senha_nova and v_u.trocar_senha then
    raise exception 'Defina a sua nova senha antes de editar.';
  end if;
  perform set_config('ppa.usuario', v_u.login, true);
  perform set_config('ppa.usuario_nome', v_u.nome, true);
  return v_u;
end;
$$;

create or replace function private.ppa_exige_admin(p_token text)
returns private.usuarios
language plpgsql security definer set search_path = '' as $$
declare
  v_u private.usuarios := private.ppa_usuario_atual(p_token);
begin
  if v_u.papel <> 'admin' then
    raise exception 'Somente administradores podem fazer isso.';
  end if;
  return v_u;
end;
$$;

create or replace function private.ppa_registrar(p_acao text, p_registro text, p_resumo text,
                                                 p_alteracoes jsonb default null)
returns void language sql security definer set search_path = '' as $$
  insert into private.auditoria (usuario, nome, acao, tabela, registro, resumo, alteracoes)
  values (coalesce(nullif(current_setting('ppa.usuario', true), ''), 'sistema'),
          nullif(current_setting('ppa.usuario_nome', true), ''),
          p_acao, 'usuarios', p_registro, p_resumo, p_alteracoes)
$$;

-- -----------------------------------------------------------------------------
-- 3. Todas as funções admin_* passam a exigir login
--    (todas chamam public._ppa_check_pin; o parâmetro p_pin agora leva a sessão)
-- -----------------------------------------------------------------------------
do $$
declare
  rt   text := pg_get_function_result('public._ppa_check_pin(text)'::regprocedure);
  body text := $b$
    begin
      perform private.ppa_usuario_atual(p_pin);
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
revoke all on function public._ppa_check_pin(text) from public, anon, authenticated;

-- A entrada só com PIN deixa de existir para a API
do $$
begin
  if to_regprocedure('public.admin_check_pin(text)') is not null then
    revoke all on function public.admin_check_pin(text) from public, anon, authenticated;
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 4. Login, sessão e senha (chamadas pelo painel)
-- -----------------------------------------------------------------------------
create or replace function public.ppa_login(p_login text, p_senha text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_login text := left(lower(btrim(coalesce(p_login, ''))), 60);
  v_u     private.usuarios;
  v_ok    boolean;
  v_token text;
  v_exp   timestamptz := now() + interval '12 hours';
begin
  if (select count(*) from private.login_tentativas
      where not ok and login = v_login and at > now() - interval '15 minutes') >= 8
     or (select count(*) from private.login_tentativas
         where not ok and at > now() - interval '15 minutes') >= 60 then
    raise exception 'Muitas tentativas sem sucesso. Aguarde 15 minutos.';
  end if;

  select * into v_u from private.usuarios where login = v_login;
  if v_u.id is null then
    perform extensions.crypt(coalesce(p_senha, ''), extensions.gen_salt('bf', 10)); -- mesmo tempo de resposta
    v_ok := false;
  else
    v_ok := v_u.ativo and p_senha is not null and v_u.senha_hash = extensions.crypt(p_senha, v_u.senha_hash);
  end if;

  insert into private.login_tentativas (login, ok) values (v_login, v_ok);
  delete from private.login_tentativas where at < now() - interval '1 day';
  if not v_ok then
    return jsonb_build_object('ok', false, 'erro', 'Usuário ou senha incorretos.');
  end if;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into private.sessoes (token_hash, usuario_id, expira_em)
  values (private.ppa_token_hash(v_token), v_u.id, v_exp);
  delete from private.sessoes where expira_em < now() or ultimo_uso < now() - interval '2 hours';
  update private.usuarios set ultimo_acesso = now() where id = v_u.id;
  insert into private.auditoria (usuario, nome, acao, resumo)
  values (v_u.login, v_u.nome, 'LOGIN', 'Entrou no painel');

  return jsonb_build_object('ok', true, 'token', v_token, 'perfil', private.ppa_perfil(v_u));
end;
$$;

create or replace function public.ppa_sessao(p_token text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_u private.usuarios := private.ppa_sessao_usuario(p_token);
begin
  if v_u.id is null then
    return null;
  end if;
  return private.ppa_perfil(v_u);
end;
$$;

create or replace function public.ppa_logout(p_token text)
returns void language sql security definer set search_path = '' as $$
  delete from private.sessoes where token_hash = private.ppa_token_hash(p_token)
$$;

create or replace function public.ppa_trocar_senha(p_token text, p_senha_atual text, p_senha_nova text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_u private.usuarios := private.ppa_usuario_atual(p_token, false);
begin
  if (select count(*) from private.login_tentativas
      where not ok and login = v_u.login and at > now() - interval '15 minutes') >= 8 then
    raise exception 'Muitas tentativas sem sucesso. Aguarde 15 minutos.';
  end if;
  if p_senha_atual is null or v_u.senha_hash <> extensions.crypt(p_senha_atual, v_u.senha_hash) then
    insert into private.login_tentativas (login, ok) values (v_u.login, false);
    return jsonb_build_object('ok', false, 'erro', 'A senha atual não confere.');
  end if;
  if not private.ppa_senha_ok(p_senha_nova) then
    return jsonb_build_object('ok', false, 'erro', 'A nova senha precisa de 10 a 72 caracteres, com letras e números.');
  end if;
  if p_senha_nova = p_senha_atual then
    return jsonb_build_object('ok', false, 'erro', 'A nova senha precisa ser diferente da atual.');
  end if;

  update private.usuarios
  set senha_hash = extensions.crypt(p_senha_nova, extensions.gen_salt('bf', 10)),
      trocar_senha = false,
      senha_alterada_em = now()
  where id = v_u.id;
  -- encerra as outras sessões dessa pessoa (fica só a atual)
  delete from private.sessoes
  where usuario_id = v_u.id and token_hash <> private.ppa_token_hash(p_token);
  perform private.ppa_registrar('SENHA', v_u.login, 'Trocou a própria senha');

  v_u.trocar_senha := false;
  return jsonb_build_object('ok', true, 'perfil', private.ppa_perfil(v_u));
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Gestão de usuários (somente administradores)
-- -----------------------------------------------------------------------------
create or replace function public.admin_usuarios(p_pin text)
returns table (id bigint, login text, nome text, papel text, ativo boolean, trocar_senha boolean,
               criado_em timestamptz, criado_por text, ultimo_acesso timestamptz)
language plpgsql security definer set search_path = '' as $$
begin
  perform private.ppa_exige_admin(p_pin);
  return query
    select u.id, u.login, u.nome, u.papel, u.ativo, u.trocar_senha, u.criado_em, u.criado_por, u.ultimo_acesso
    from private.usuarios u
    order by u.ativo desc, u.nome;
end;
$$;

create or replace function public.admin_usuario_criar(p_pin text, p_login text, p_nome text,
                                                      p_papel text, p_senha text)
returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_adm   private.usuarios := private.ppa_exige_admin(p_pin);
  v_login text := lower(btrim(coalesce(p_login, '')));
  v_nome  text := btrim(coalesce(p_nome, ''));
  v_id    bigint;
begin
  if v_login !~ '^[a-z0-9]+([._-][a-z0-9]+)*$' or length(v_login) not between 3 and 40 then
    raise exception 'Login inválido: use 3 a 40 letras minúsculas, números e . _ - (ex.: maria.silva).';
  end if;
  if length(v_nome) not between 2 and 120 then
    raise exception 'Informe o nome da pessoa.';
  end if;
  if coalesce(p_papel, '') not in ('admin', 'editor') then
    raise exception 'Perfil inválido.';
  end if;
  if not private.ppa_senha_ok(p_senha) then
    raise exception 'A senha inicial precisa de 10 a 72 caracteres, com letras e números.';
  end if;
  if exists (select 1 from private.usuarios u where u.login = v_login) then
    raise exception 'Já existe um usuário com o login %.', v_login;
  end if;

  insert into private.usuarios (login, nome, senha_hash, papel, trocar_senha, criado_por)
  values (v_login, v_nome, extensions.crypt(p_senha, extensions.gen_salt('bf', 10)), p_papel, true, v_adm.login)
  returning private.usuarios.id into v_id;

  perform private.ppa_registrar('USUARIO_CRIADO', v_login,
    format('Cadastrou %s (%s) como %s', v_nome, v_login, case p_papel when 'admin' then 'administrador' else 'editor' end));
  return v_id;
end;
$$;

create or replace function public.admin_usuario_atualizar(p_pin text, p_id bigint, p_nome text,
                                                          p_papel text, p_ativo boolean)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_adm  private.usuarios := private.ppa_exige_admin(p_pin);
  v_old  private.usuarios;
  v_nome text := btrim(coalesce(p_nome, ''));
  v_alt  jsonb := '{}';
begin
  select * into v_old from private.usuarios u where u.id = p_id for update;
  if v_old.id is null then
    raise exception 'Usuário não encontrado.';
  end if;
  if length(v_nome) not between 2 and 120 then
    raise exception 'Informe o nome da pessoa.';
  end if;
  if coalesce(p_papel, '') not in ('admin', 'editor') or p_ativo is null then
    raise exception 'Dados inválidos.';
  end if;
  if v_old.id = v_adm.id and (p_papel <> 'admin' or not p_ativo) then
    raise exception 'Você não pode tirar o seu próprio acesso de administrador.';
  end if;

  if v_old.nome is distinct from v_nome then v_alt := v_alt || jsonb_build_object('nome', jsonb_build_array(v_old.nome, v_nome)); end if;
  if v_old.papel is distinct from p_papel then v_alt := v_alt || jsonb_build_object('papel', jsonb_build_array(v_old.papel, p_papel)); end if;
  if v_old.ativo is distinct from p_ativo then v_alt := v_alt || jsonb_build_object('ativo', jsonb_build_array(v_old.ativo, p_ativo)); end if;
  if v_alt = '{}' then
    return;
  end if;

  update private.usuarios set nome = v_nome, papel = p_papel, ativo = p_ativo where id = p_id;
  if not exists (select 1 from private.usuarios where papel = 'admin' and ativo) then
    raise exception 'O painel precisa de pelo menos um administrador ativo.';
  end if;
  if not p_ativo or p_papel <> v_old.papel then
    delete from private.sessoes where usuario_id = p_id;  -- vale no próximo acesso
  end if;
  perform private.ppa_registrar('USUARIO_ALTERADO', v_old.login, format('Alterou o usuário %s', v_old.login), v_alt);
end;
$$;

create or replace function public.admin_usuario_redefinir_senha(p_pin text, p_id bigint, p_senha text)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_adm private.usuarios := private.ppa_exige_admin(p_pin);
  v_u   private.usuarios;
begin
  select * into v_u from private.usuarios u where u.id = p_id;
  if v_u.id is null then
    raise exception 'Usuário não encontrado.';
  end if;
  if v_u.id = v_adm.id then
    raise exception 'Para trocar a sua própria senha, use "Minha conta".';
  end if;
  if not private.ppa_senha_ok(p_senha) then
    raise exception 'A senha provisória precisa de 10 a 72 caracteres, com letras e números.';
  end if;
  update private.usuarios
  set senha_hash = extensions.crypt(p_senha, extensions.gen_salt('bf', 10)),
      trocar_senha = true,
      senha_alterada_em = now()
  where id = p_id;
  delete from private.sessoes where usuario_id = p_id;
  delete from private.login_tentativas where login = v_u.login;  -- libera um bloqueio por tentativas
  perform private.ppa_registrar('SENHA_REDEFINIDA', v_u.login, format('Redefiniu a senha de %s', v_u.login));
end;
$$;

-- Histórico de alterações (mais recentes primeiro; p_antes_id pagina)
create or replace function public.admin_auditoria(p_pin text, p_limite integer default 100,
                                                  p_antes_id bigint default null,
                                                  p_usuario text default null, p_busca text default null)
returns table (id bigint, em timestamptz, usuario text, nome text, acao text, tabela text,
               registro text, resumo text, alteracoes jsonb)
language plpgsql security definer set search_path = '' as $$
declare
  v_busca text := nullif(btrim(coalesce(p_busca, '')), '');
begin
  perform private.ppa_exige_admin(p_pin);
  return query
    select a.id, a.em, a.usuario, coalesce(a.nome, u.nome), a.acao, a.tabela, a.registro, a.resumo, a.alteracoes
    from private.auditoria a
    left join private.usuarios u on u.login = a.usuario
    where (p_antes_id is null or a.id < p_antes_id)
      and (nullif(p_usuario, '') is null or a.usuario = p_usuario)
      and (v_busca is null
           or concat_ws(' ', a.registro, a.resumo, a.alteracoes::text, a.tabela) ilike '%' || v_busca || '%')
    order by a.id desc
    limit greatest(1, least(coalesce(p_limite, 100), 500));
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Gatilhos de auditoria: registram quem alterou o quê em cada tabela
-- -----------------------------------------------------------------------------
create or replace function private.ppa_auditar()
returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_old  jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  v_new  jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  v_row  jsonb := coalesce(v_new, v_old);
  v_alt  jsonb := '{}';
  v_reg  text;
  v_de   jsonb;
  v_para jsonb;
  k      text;
begin
  for k in select jsonb_object_keys(coalesce(v_new, '{}'::jsonb) || coalesce(v_old, '{}'::jsonb)) loop
    continue when k in ('atualizado_em', 'created_at', 'updated_at');
    v_de := v_old -> k;
    v_para := v_new -> k;
    continue when v_de is not distinct from v_para;
    continue when tg_op <> 'UPDATE' and (coalesce(v_de, v_para) = 'null'::jsonb or k = 'id');
    if k in ('photo_data', 'oes') then  -- conteúdo grande: registra só que mudou
      v_de := case when v_de is null or v_de = 'null'::jsonb then null else to_jsonb('(conteúdo)'::text) end;
      v_para := case when v_para is null or v_para = 'null'::jsonb then null else to_jsonb('(conteúdo novo)'::text) end;
    end if;
    v_alt := v_alt || jsonb_build_object(k, jsonb_build_array(v_de, v_para));
  end loop;
  if v_alt = '{}'::jsonb then
    return null;
  end if;

  v_reg := case tg_table_name
    when 'ppa_initiatives'    then concat_ws(' · ', nullif(v_row ->> 'numero', ''), nullif(v_row ->> 'gestor', ''))
    when 'ppa_gestores'       then v_row ->> 'nome'
    when 'gestor_photos'      then v_row ->> 'gestor_name'
    when 'ppa_snapshots'      then v_row ->> 'label'
    when 'ppa_fmea_overrides' then v_row ->> 'item_key'
    when 'gestor_emails'      then v_row ->> 'nome'
    else v_row ->> 'id'
  end;

  insert into private.auditoria (usuario, nome, acao, tabela, registro, alteracoes)
  values (coalesce(nullif(current_setting('ppa.usuario', true), ''), 'sistema'),
          nullif(current_setting('ppa.usuario_nome', true), ''),
          tg_op, tg_table_name, v_reg, v_alt);
  return null;
end;
$$;

do $$
declare
  t text;
begin
  foreach t in array array['public.ppa_initiatives', 'public.ppa_gestores', 'public.gestor_photos',
                           'public.ppa_snapshots', 'public.ppa_fmea_overrides', 'private.gestor_emails']
  loop
    if to_regclass(t) is not null then
      execute format('drop trigger if exists ppa_auditoria on %s', t);
      execute format('create trigger ppa_auditoria after insert or update or delete on %s '
                  || 'for each row execute function private.ppa_auditar()', t);
    end if;
  end loop;
end $$;

-- -----------------------------------------------------------------------------
-- 7. Permissões
-- -----------------------------------------------------------------------------
revoke all on all tables in schema private from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;

do $$
declare
  f text;
begin
  foreach f in array array[
    'public.ppa_login(text, text)', 'public.ppa_sessao(text)', 'public.ppa_logout(text)',
    'public.ppa_trocar_senha(text, text, text)', 'public.admin_usuarios(text)',
    'public.admin_usuario_criar(text, text, text, text, text)',
    'public.admin_usuario_atualizar(text, bigint, text, text, boolean)',
    'public.admin_usuario_redefinir_senha(text, bigint, text)',
    'public.admin_auditoria(text, integer, bigint, text, text)']
  loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon, authenticated', f);
  end loop;
end $$;

commit;

-- -----------------------------------------------------------------------------
-- 8. CONFERÊNCIA (rode depois, numa consulta nova; só leitura)
--    Esperado: 1 usuário (luiz.pereira, admin, ativo) e a checagem chamando
--    private.ppa_usuario_atual.
-- -----------------------------------------------------------------------------
-- select login, nome, papel, ativo, trocar_senha from private.usuarios;
-- select replace(pg_get_functiondef('public._ppa_check_pin(text)'::regprocedure), chr(10), ' ');
-- select em, usuario, acao, tabela, registro, alteracoes from private.auditoria order by id desc limit 20;
