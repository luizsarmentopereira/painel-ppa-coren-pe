-- =============================================================================
-- Alertas por e-mail do preenchimento mensal das IEs — Painel PPA 2025/2027
-- COREN-PE
--
-- O que faz:
--   * Prazo de cada mês = último dia útil (pula sábado, domingo e os feriados
--     da tabela private.feriados).
--   * Em dias úteis, às 08:00 (Recife), o Supabase confere se hoje é dia de
--     alerta: 5 dias úteis antes do prazo, 1 dia útil antes, ou o próprio dia.
--   * Nesses dias, manda 1 e-mail para cada gestor que ainda tem IE ativa
--     (EM ANDAMENTO / NÃO INICIADA) sem atualização no mês. Quem já atualizou
--     todas as suas IEs não recebe. Concluídas, canceladas e descontinuadas
--     não contam.
--   * O e-mail sai pelo Resend (resend.com), num só pedido por dia.
--   * Os e-mails dos gestores ficam no esquema private: a API pública não os
--     lê; o painel só os vê no modo admin, com o PIN.
--
-- Pré-requisito: o script seguranca.sql já aplicado (usa _ppa_check_pin).
--
-- Como usar: SQL Editor do Supabase > New query > cole TUDO > Run.
-- Não há segredo neste arquivo. A chave do Resend vai no Vault, numa
-- consulta separada (veja o passo a passo em ALERTAS.md).
-- Pode rodar de novo quando quiser: não apaga e-mails, feriados nem histórico.
-- =============================================================================

begin;

create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron;

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 1. Data da última atualização de cada IE
-- -----------------------------------------------------------------------------
alter table public.ppa_initiatives add column if not exists atualizado_em timestamptz;

-- Salvar uma IE (mesmo sem mudar nada) conta como preenchimento do mês.
-- Só trocar o gestor ou o rótulo de compartilhamento não conta.
create or replace function private.ppa_marca_atualizacao()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.atualizado_em := coalesce(new.atualizado_em, now());
  elsif new.atualizado_em is distinct from old.atualizado_em then
    null; -- confirmação explícita (admin_confirmar_preenchimento)
  elsif (new.gestor is distinct from old.gestor
         or new.gestor_original is distinct from old.gestor_original)
        and (to_jsonb(new) - 'gestor' - 'gestor_original')
            = (to_jsonb(old) - 'gestor' - 'gestor_original') then
    null; -- só mudou o gestor / rótulo: não é preenchimento
  else
    new.atualizado_em := now();
  end if;
  return new;
end $$;

drop trigger if exists ppa_initiatives_atualizado_em on public.ppa_initiatives;
create trigger ppa_initiatives_atualizado_em
  before insert or update on public.ppa_initiatives
  for each row execute function private.ppa_marca_atualizacao();

-- -----------------------------------------------------------------------------
-- 2. Tabelas privadas: e-mails, configuração, feriados e histórico
-- -----------------------------------------------------------------------------
create table if not exists private.gestor_emails (
  nome          text primary key,
  email         text not null check (email ~* '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[a-z]{2,}$'),
  atualizado_em timestamptz not null default now()
);

create table if not exists private.alerta_config (
  id             int primary key default 1 check (id = 1),
  ativo          boolean not null default true,
  -- Até o domínio do COREN-PE ser validado no Resend, só funciona o remetente
  -- de teste abaixo, e só para o e-mail dono da conta do Resend.
  remetente      text not null default 'Painel PPA COREN-PE <onboarding@resend.dev>',
  responder_para text,          -- ex.: e-mail da ASPLAQ (respostas dos gestores)
  painel_url     text,          -- link do painel no e-mail (opcional)
  email_teste    text           -- preenchido = modo teste: tudo vai só para ele
);
insert into private.alerta_config (id) values (1) on conflict (id) do nothing;

create table if not exists private.feriados (
  data      date primary key,
  descricao text not null
);
-- Feriados nacionais, de Pernambuco e do Recife + pontos facultativos usuais.
-- Ajuste à vontade: insert / delete nesta tabela.
insert into private.feriados (data, descricao) values
  ('2026-01-01', 'Confraternização Universal'),
  ('2026-02-16', 'Carnaval'), ('2026-02-17', 'Carnaval'),
  ('2026-03-06', 'Data Magna de Pernambuco'),
  ('2026-04-03', 'Sexta-feira Santa'),
  ('2026-04-21', 'Tiradentes'),
  ('2026-05-01', 'Dia do Trabalho'),
  ('2026-06-04', 'Corpus Christi'),
  ('2026-06-24', 'São João'),
  ('2026-07-16', 'Nossa Senhora do Carmo (Recife)'),
  ('2026-09-07', 'Independência'),
  ('2026-10-12', 'Nossa Senhora Aparecida'),
  ('2026-11-02', 'Finados'),
  ('2026-11-15', 'Proclamação da República'),
  ('2026-11-20', 'Consciência Negra'),
  ('2026-12-08', 'Nossa Senhora da Conceição (Recife)'),
  ('2026-12-25', 'Natal'),
  ('2027-01-01', 'Confraternização Universal'),
  ('2027-02-08', 'Carnaval'), ('2027-02-09', 'Carnaval'),
  ('2027-03-06', 'Data Magna de Pernambuco'),
  ('2027-03-26', 'Sexta-feira Santa'),
  ('2027-04-21', 'Tiradentes'),
  ('2027-05-01', 'Dia do Trabalho'),
  ('2027-05-27', 'Corpus Christi'),
  ('2027-06-24', 'São João'),
  ('2027-07-16', 'Nossa Senhora do Carmo (Recife)'),
  ('2027-09-07', 'Independência'),
  ('2027-10-12', 'Nossa Senhora Aparecida'),
  ('2027-11-02', 'Finados'),
  ('2027-11-15', 'Proclamação da República'),
  ('2027-11-20', 'Consciência Negra'),
  ('2027-12-08', 'Nossa Senhora da Conceição (Recife)'),
  ('2027-12-25', 'Natal')
on conflict (data) do nothing;

create table if not exists private.alerta_log (
  id          bigserial primary key,
  enviado_em  timestamptz not null default now(),
  prazo       date not null,
  tipo        text not null,     -- 5_dias | 1_dia | hoje
  gestor      text not null,
  email       text,
  n_ies       int,
  teste       boolean not null default false,
  request_id  bigint,            -- pedido do pg_net (net._http_response.id)
  http_status int,
  resposta    text,
  erro        text
);
create index if not exists alerta_log_prazo_idx on private.alerta_log (prazo, tipo, gestor);

-- -----------------------------------------------------------------------------
-- 3. Calendário
-- -----------------------------------------------------------------------------
create or replace function private.ppa_hoje()
returns date language sql stable set search_path = ''
as $$ select (now() at time zone 'America/Recife')::date $$;

create or replace function private.ppa_dia_util(d date)
returns boolean language sql stable set search_path = ''
as $$
  select extract(isodow from d) < 6
     and not exists (select 1 from private.feriados f where f.data = d)
$$;

-- Prazo final do mês de p_ref: último dia útil.
create or replace function private.ppa_prazo(p_ref date)
returns date language plpgsql stable set search_path = ''
as $$
declare d date := (date_trunc('month', p_ref) + interval '1 month - 1 day')::date;
begin
  while not private.ppa_dia_util(d) loop d := d - 1; end loop;
  return d;
end $$;

-- n-ésimo dia útil antes de d.
create or replace function private.ppa_dia_util_antes(d date, n int)
returns date language plpgsql stable set search_path = ''
as $$
declare k int := 0;
begin
  while k < n loop
    d := d - 1;
    if private.ppa_dia_util(d) then k := k + 1; end if;
  end loop;
  return d;
end $$;

-- Datas dos alertas dos próximos meses (para conferir):
--   select * from private.ppa_calendario();
create or replace function private.ppa_calendario(p_meses int default 12)
returns table (mes text, alerta_5_dias date, alerta_1_dia date, prazo_final date)
language sql stable set search_path = ''
as $$
  select to_char(m, 'MM/YYYY'),
         private.ppa_dia_util_antes(private.ppa_prazo(m::date), 5),
         private.ppa_dia_util_antes(private.ppa_prazo(m::date), 1),
         private.ppa_prazo(m::date)
  from generate_series(date_trunc('month', private.ppa_hoje()),
                       date_trunc('month', private.ppa_hoje()) + make_interval(months => p_meses - 1),
                       interval '1 month') m
$$;

-- Tipo de alerta de um dia (null = não é dia de alerta).
create or replace function private.ppa_tipo_alerta(p_dia date)
returns text language plpgsql stable set search_path = ''
as $$
declare v_prazo date := private.ppa_prazo(p_dia);
begin
  if p_dia = v_prazo then return 'hoje'; end if;
  if p_dia = private.ppa_dia_util_antes(v_prazo, 1) then return '1_dia'; end if;
  if p_dia = private.ppa_dia_util_antes(v_prazo, 5) then return '5_dias'; end if;
  return null;
end $$;

-- -----------------------------------------------------------------------------
-- 4. Pendências
-- -----------------------------------------------------------------------------
-- Mesma unificação de nomes do painel (GESTOR_ALIASES no index.html).
create or replace function private.ppa_canon_gestor(p text)
returns text language sql immutable set search_path = ''
as $$
  select case v when 'Deiglison Santana' then 'Deiglisson Santana' else v end
  from (select regexp_replace(btrim(coalesce(p, '')), '\s+', ' ', 'g') as v) s
$$;

create or replace function private.ppa_ie_ativa(p_status text)
returns boolean language sql immutable set search_path = ''
as $$
  select upper(btrim(coalesce(p_status, ''))) not in
         ('CONCLUÍDO', 'CONCLUIDO', 'CONCLUÍDA', 'CONCLUIDA', 'CANCELADA', 'CANCELADO', 'DESCONTINUADA', 'DESCONTINUADO')
$$;

-- Gestores com IE ativa sem atualização no mês de p_dia.
--   select gestor, email, jsonb_array_length(ies) from private.ppa_pendencias();
create or replace function private.ppa_pendencias(p_dia date default null)
returns table (gestor text, email text, ies jsonb)
language sql stable security definer set search_path = ''
as $$
  with ref as (select date_trunc('month', coalesce(p_dia, private.ppa_hoje()))::date as inicio_mes)
  select g.nome, e.email,
         jsonb_agg(jsonb_build_object(
                     'oe', coalesce(substring(i.objetivo from '(\d+)'), ''),
                     'numero', coalesce(i.numero, ''),
                     'iniciativa', coalesce(i.iniciativa, ''),
                     'status', coalesce(i.status, ''),
                     'atualizado_em', i.atualizado_em)
                   order by substring(i.objetivo from '(\d+)'), i.numero)
  from public.ppa_initiatives i
  cross join ref
  cross join lateral (select private.ppa_canon_gestor(i.gestor) as nome) g
  left join private.gestor_emails e on lower(e.nome) = lower(g.nome)
  where g.nome <> ''
    and private.ppa_ie_ativa(i.status)
    and (i.atualizado_em is null
         or (i.atualizado_em at time zone 'America/Recife')::date < ref.inicio_mes)
  group by g.nome, e.email
$$;

-- -----------------------------------------------------------------------------
-- 5. Envio
-- -----------------------------------------------------------------------------
create or replace function private.html_esc(p text)
returns text language sql immutable set search_path = ''
as $$
  select replace(replace(replace(replace(replace(coalesce(p, ''),
         '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;'), '''', '&#39;')
$$;

create or replace function private.ppa_nome_mes(d date)
returns text language sql immutable set search_path = ''
as $$
  select (array['janeiro','fevereiro','março','abril','maio','junho','julho',
                'agosto','setembro','outubro','novembro','dezembro'])[extract(month from d)::int]
         || '/' || extract(year from d)::int
$$;

-- Copia as respostas do Resend (pg_net guarda só por algumas horas) para o histórico.
create or replace function private.ppa_registrar_respostas()
returns int language plpgsql security definer set search_path = ''
as $$
declare n int;
begin
  update private.alerta_log l
     set http_status = r.status_code,
         resposta    = left(coalesce(r.content, r.error_msg, ''), 500)
    from net._http_response r
   where r.id = l.request_id and l.http_status is null;
  get diagnostics n = row_count;
  return n;
end $$;

-- Envia os alertas do dia. O agendamento chama sem argumentos.
-- Para testar (com alerta_config.email_teste preenchido):
--   select * from private.enviar_alertas_ppa(p_tipo => '5_dias', p_limite => 2);
create or replace function private.enviar_alertas_ppa(
  p_dia    date default null,   -- data de referência (padrão: hoje no Recife)
  p_tipo   text default null,   -- força 5_dias | 1_dia | hoje (testes)
  p_limite int  default null    -- no máximo N e-mails (testes)
)
returns table (gestor text, email text, n_ies int, situacao text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dia    date := coalesce(p_dia, private.ppa_hoje());
  v_prazo  date := private.ppa_prazo(v_dia);
  v_tipo   text := coalesce(p_tipo, private.ppa_tipo_alerta(v_dia));
  c        private.alerta_config;
  v_key    text;
  v_teste  boolean;
  v_mes    text := private.ppa_nome_mes(v_dia);
  v_prazo_txt text := to_char(v_prazo, 'DD/MM/YYYY');
  v_assunto text;
  v_frase  text;
  v_html   text;
  v_texto  text;
  v_linhas text;
  v_lista  text;
  v_to     text;
  v_lote   jsonb := '[]'::jsonb;
  v_ids    bigint[] := '{}';
  v_req    bigint;
  v_n      int := 0;
  v_log    bigint;
  r        record;
begin
  perform private.ppa_registrar_respostas();

  if v_tipo is null then return; end if;  -- hoje não é dia de alerta
  if v_tipo not in ('5_dias', '1_dia', 'hoje') then
    raise exception 'Tipo de alerta inválido: % (use 5_dias, 1_dia ou hoje)', v_tipo;
  end if;

  select * into c from private.alerta_config where id = 1;
  if not coalesce(c.ativo, false) then
    situacao := 'alertas desativados (private.alerta_config.ativo = false)';
    return next; return;
  end if;
  v_teste := nullif(btrim(c.email_teste), '') is not null;

  select s.decrypted_secret into v_key
    from vault.decrypted_secrets s where s.name = 'resend_api_key' limit 1;
  if nullif(btrim(v_key), '') is null then
    raise exception 'Chave do Resend não encontrada no Vault (nome: resend_api_key). Veja ALERTAS.md.';
  end if;

  v_assunto := case v_tipo
    when '5_dias' then 'PPA: faltam 5 dias úteis para o preenchimento de ' || v_mes
    when '1_dia'  then 'PPA: o preenchimento de ' || v_mes || ' termina amanhã'
    else               'PPA: hoje é o último dia do preenchimento de ' || v_mes end;
  v_frase := format(case v_tipo
    when '5_dias' then 'Faltam <strong>5 dias úteis</strong> para o fim do prazo do preenchimento de <strong>%1$s</strong>, que termina em <strong>%2$s</strong>.'
    when '1_dia'  then 'O prazo do preenchimento de <strong>%1$s</strong> termina <strong>amanhã, %2$s</strong>.'
    else               '<strong>Hoje, %2$s, é o último dia</strong> do preenchimento de <strong>%1$s</strong>.' end,
    private.html_esc(v_mes), v_prazo_txt);

  for r in select * from private.ppa_pendencias(v_dia) p order by p.gestor loop
    exit when p_limite is not null and v_n >= p_limite;
    gestor := r.gestor; email := r.email; n_ies := jsonb_array_length(r.ies);

    -- No modo teste, até quem está sem e-mail gera o aviso (vai para o e-mail de teste).
    if r.email is null and not v_teste then
      situacao := 'sem e-mail cadastrado';
      insert into private.alerta_log (prazo, tipo, gestor, n_ies, teste, erro)
      values (v_prazo, v_tipo, r.gestor, n_ies, v_teste, 'sem e-mail cadastrado');
      return next; continue;
    end if;

    if not v_teste and exists (
         select 1 from private.alerta_log l
          where l.prazo = v_prazo and l.tipo = v_tipo and l.gestor = r.gestor
            and not l.teste and l.request_id is not null
            and coalesce(l.http_status, 200) between 200 and 299) then
      situacao := 'já enviado antes';
      return next; continue;
    end if;

    select string_agg(format(
             '<tr><td style="padding:6px 8px;border-bottom:1px solid #e2e8f0;white-space:nowrap"><strong>OE%s · %s</strong></td>'
             '<td style="padding:6px 8px;border-bottom:1px solid #e2e8f0">%s</td>'
             '<td style="padding:6px 8px;border-bottom:1px solid #e2e8f0;white-space:nowrap">%s</td></tr>',
             private.html_esc(x->>'oe'), private.html_esc(rtrim(x->>'numero', '.')),
             private.html_esc(left(x->>'iniciativa', 180) || case when length(x->>'iniciativa') > 180 then '…' else '' end),
             private.html_esc(x->>'status')), ''),
           string_agg(format('- OE%s %s: %s (%s)', x->>'oe', rtrim(x->>'numero', '.'),
             left(x->>'iniciativa', 120), x->>'status'), E'\n')
      into v_linhas, v_lista
      from jsonb_array_elements(r.ies) x;

    v_html := format(
      '<div style="font-family:Arial,Helvetica,sans-serif;color:#1e293b;max-width:640px">'
      '<h2 style="color:#0F2C59;margin:0 0 12px">Preenchimento mensal do PPA 2025/2027</h2>'
      '<p>Olá, %s.</p>'
      '<p>%s</p>'
      '<p>Você tem <strong>%s</strong> iniciativa(s) estratégica(s) ainda sem atualização neste mês:</p>'
      '<table style="border-collapse:collapse;font-size:13px;width:100%%">'
      '<tr style="background:#f1f5f9;text-align:left"><th style="padding:6px 8px">IE</th><th style="padding:6px 8px">Iniciativa</th><th style="padding:6px 8px">Status atual</th></tr>'
      '%s</table>%s'
      '<p style="font-size:12px;color:#64748b;margin-top:20px">Mensagem automática da ASPLAQ / COREN-PE. '
      'Se você já enviou a atualização, desconsidere este aviso.</p></div>',
      private.html_esc(r.gestor), v_frase, n_ies, v_linhas,
      case when nullif(btrim(c.painel_url), '') is null then ''
           else format('<p style="margin-top:16px"><a href="%s" style="background:#1E56A0;color:#fff;padding:10px 16px;border-radius:8px;text-decoration:none;display:inline-block">Abrir o painel do PPA</a></p>',
                       private.html_esc(c.painel_url)) end);

    v_texto := format(E'Olá, %s.\n\n%s\n\nIEs sem atualização neste mês (%s):\n%s\n\n%sMensagem automática da ASPLAQ / COREN-PE. Se você já enviou a atualização, desconsidere este aviso.',
      r.gestor, regexp_replace(v_frase, '<[^>]+>', '', 'g'), n_ies, v_lista,
      case when nullif(btrim(c.painel_url), '') is null then '' else 'Painel: ' || c.painel_url || E'\n\n' end);

    v_to := case when v_teste then btrim(c.email_teste) else r.email end;

    v_lote := v_lote || jsonb_build_array(
      jsonb_strip_nulls(jsonb_build_object(
        'from', c.remetente,
        'to', jsonb_build_array(v_to),
        'reply_to', nullif(btrim(c.responder_para), ''),
        'subject', case when v_teste then '[TESTE → ' || r.gestor || '] ' else '' end || v_assunto,
        'html', v_html,
        'text', v_texto)));

    insert into private.alerta_log (prazo, tipo, gestor, email, n_ies, teste)
    values (v_prazo, v_tipo, r.gestor, v_to, n_ies, v_teste)
    returning id into v_log;
    v_ids := v_ids || v_log;
    v_n := v_n + 1;

    situacao := case when v_teste then 'enviado (teste) para ' || v_to else 'enviado' end;
    return next;

    -- O Resend aceita até 100 e-mails por pedido (/emails/batch).
    if jsonb_array_length(v_lote) = 100 then
      select net.http_post(
               url := 'https://api.resend.com/emails/batch',
               body := v_lote,
               headers := jsonb_build_object('Authorization', 'Bearer ' || v_key,
                                             'Content-Type', 'application/json'),
               timeout_milliseconds := 15000) into v_req;
      update private.alerta_log set request_id = v_req where id = any (v_ids);
      v_lote := '[]'::jsonb; v_ids := '{}';
    end if;
  end loop;

  if jsonb_array_length(v_lote) > 0 then
    select net.http_post(
             url := 'https://api.resend.com/emails/batch',
             body := v_lote,
             headers := jsonb_build_object('Authorization', 'Bearer ' || v_key,
                                           'Content-Type', 'application/json'),
             timeout_milliseconds := 15000) into v_req;
    update private.alerta_log set request_id = v_req where id = any (v_ids);
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 6. Funções do painel (modo admin, com PIN)
-- -----------------------------------------------------------------------------
create or replace function public.admin_list_gestor_emails(p_pin text)
returns table (nome text, email text)
language plpgsql security definer set search_path = ''
as $$
begin
  perform public._ppa_check_pin(p_pin);
  return query select e.nome, e.email from private.gestor_emails e order by e.nome;
end $$;

-- E-mail vazio = remove.
create or replace function public.admin_set_gestor_email(p_pin text, p_nome text, p_email text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_nome  text := private.ppa_canon_gestor(p_nome);
  v_email text := lower(btrim(coalesce(p_email, '')));
begin
  perform public._ppa_check_pin(p_pin);
  if v_nome = '' then raise exception 'Nome do gestor é obrigatório'; end if;
  if v_email = '' then
    delete from private.gestor_emails where lower(nome) = lower(v_nome);
    return;
  end if;
  if v_email !~* '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[a-z]{2,}$' then
    raise exception 'E-mail inválido para %: %', v_nome, v_email;
  end if;
  delete from private.gestor_emails where lower(nome) = lower(v_nome) and nome <> v_nome;
  insert into private.gestor_emails (nome, email) values (v_nome, v_email)
  on conflict (nome) do update set email = excluded.email, atualizado_em = now();
end $$;

-- Marca como atualizadas no mês todas as IEs ativas de um gestor
-- ("Confirmar preenchimento" no painel, quando não houve mudança a salvar).
create or replace function public.admin_confirmar_preenchimento(p_pin text, p_gestor text)
returns int
language plpgsql security definer set search_path = ''
as $$
declare n int;
begin
  perform public._ppa_check_pin(p_pin);
  update public.ppa_initiatives i
     set atualizado_em = now()
   where private.ppa_canon_gestor(i.gestor) = private.ppa_canon_gestor(p_gestor)
     and private.ppa_ie_ativa(i.status);
  get diagnostics n = row_count;
  return n;
end $$;

-- Resumo para o quadro "E-mails e alertas" do painel.
create or replace function public.admin_alertas_status(p_pin text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_hoje  date := private.ppa_hoje();
  v_prazo date := private.ppa_prazo(v_hoje);
  c       private.alerta_config;
  v_out   jsonb;
begin
  perform public._ppa_check_pin(p_pin);
  perform private.ppa_registrar_respostas();
  select * into c from private.alerta_config where id = 1;

  select jsonb_build_object(
    'hoje', v_hoje,
    'mes', private.ppa_nome_mes(v_hoje),
    'prazo', v_prazo,
    'alerta_5_dias', private.ppa_dia_util_antes(v_prazo, 5),
    'alerta_1_dia', private.ppa_dia_util_antes(v_prazo, 1),
    'ativo', coalesce(c.ativo, false),
    'modo_teste', nullif(btrim(c.email_teste), '') is not null,
    'chave_ok', exists (select 1 from vault.decrypted_secrets s
                         where s.name = 'resend_api_key' and nullif(btrim(s.decrypted_secret), '') is not null),
    'agendado', exists (select 1 from cron.job j where j.jobname = 'ppa-alertas-email' and j.active),
    'pendentes', coalesce((select jsonb_agg(jsonb_build_object(
                     'gestor', p.gestor, 'tem_email', p.email is not null,
                     'n_ies', jsonb_array_length(p.ies)) order by p.gestor)
                   from private.ppa_pendencias(v_hoje) p), '[]'::jsonb),
    'envios', coalesce((select jsonb_agg(x order by x->>'enviado_em' desc) from (
                   select jsonb_build_object(
                     'enviado_em', l.enviado_em, 'tipo', l.tipo, 'gestor', l.gestor,
                     'n_ies', l.n_ies, 'teste', l.teste,
                     'resultado', case
                        when l.erro is not null then l.erro
                        when l.http_status is null then 'aguardando resposta'
                        when l.http_status between 200 and 299 then 'entregue ao Resend'
                        else 'falhou (HTTP ' || l.http_status || ')' end) as x
                   from private.alerta_log l order by l.enviado_em desc, l.id desc limit 30) t), '[]'::jsonb)
  ) into v_out;
  return v_out;
end $$;

-- -----------------------------------------------------------------------------
-- 7. Permissões
-- -----------------------------------------------------------------------------
revoke all on all tables    in schema private from public, anon, authenticated;
revoke all on all sequences in schema private from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;
grant execute on function public.admin_list_gestor_emails(text)            to anon, authenticated;
grant execute on function public.admin_set_gestor_email(text, text, text)  to anon, authenticated;
grant execute on function public.admin_confirmar_preenchimento(text, text) to anon, authenticated;
grant execute on function public.admin_alertas_status(text)                to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 8. Agendamento: dias úteis, 08:00 e 08:20 no Recife (11:00 e 11:20 UTC)
-- -----------------------------------------------------------------------------
select cron.schedule('ppa-alertas-email',     '0 11 * * 1-5',  'select private.enviar_alertas_ppa()');
select cron.schedule('ppa-alertas-respostas', '20 11 * * 1-5', 'select private.ppa_registrar_respostas()');

commit;
