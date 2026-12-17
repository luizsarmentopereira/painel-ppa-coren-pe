# Alertas por e-mail do preenchimento mensal

## Como funciona

- O prazo de cada mês é o **último dia útil**. Sábados, domingos e os feriados da tabela `private.feriados` não contam.
- Em dias úteis, às 08:00 (horário do Recife), o Supabase verifica se é dia de alerta:
  - **5 dias úteis antes** do prazo;
  - **1 dia útil antes**;
  - **no último dia**.
- Nos dias de alerta, cada gestor que ainda tem IE ativa (EM ANDAMENTO ou NÃO INICIADA) sem atualização no mês recebe 1 e-mail com a lista dessas IEs.
  - Quem já atualizou tudo não recebe.
  - IEs concluídas, canceladas e descontinuadas ficam de fora.
- **Contam como atualização do mês:**
  - salvar a IE no painel, mesmo sem mudar nada;
  - trocar o status;
  - o botão **Confirmar mês** no quadro "E-mails e Alertas".
- Trocar só o gestor da IE não conta como atualização.
- Os e-mails dos gestores ficam numa área do banco que a API pública não lê. Só o modo admin os vê, e eles não entram na exportação pública.

> No primeiro mês, nenhuma IE tem data de atualização registrada. Por isso, todas as IEs ativas começam como pendentes até alguém salvar ou confirmar.

## Instalação (uma vez)

### 1. Criar a conta no Resend

1. Crie uma conta em **resend.com**, de preferência com o e-mail da ASPLAQ. O plano grátis permite 3.000 e-mails por mês.
2. Vá em **API Keys → Create API Key**, com permissão **Sending access**.
3. Copie a chave. Ela começa com `re_`.

### 2. Rodar o script no Supabase

1. Abra **SQL Editor → New query**.
2. Cole **todo** o conteúdo de `supabase/alertas.sql` e clique em **Run**.

O script não tem segredo nenhum e pode ser rodado de novo sem perder nada.

Se aparecer um erro sobre `pg_cron` ou `pg_net`:

1. Ative as duas extensões em **Database → Extensions**.
2. Rode o script de novo.

### 3. Guardar a chave do Resend no Vault

Abra uma **nova** consulta, troque o texto pela chave e rode:

```sql
select vault.create_secret('COLE_A_CHAVE_AQUI', 'resend_api_key', 'Resend - alertas do PPA');
```

Depois, **apague essa consulta** da lista PRIVATE do SQL Editor, porque ela guarda a chave.

Para trocar a chave no futuro:

```sql
select vault.update_secret((select id from vault.secrets where name = 'resend_api_key'), 'NOVA_CHAVE');
```

### 4. Testar

Ative o modo teste. Nele, todos os e-mails vão só para o endereço indicado. Use o mesmo e-mail da conta do Resend: enquanto o domínio não estiver verificado, o Resend só entrega para ele.

```sql
update private.alerta_config set email_teste = 'seu-email@exemplo.org';
select * from private.enviar_alertas_ppa(p_tipo => '5_dias', p_limite => 2);
```

Devem chegar 2 e-mails com o assunto começando por `[TESTE → nome do gestor]`. O resultado também aparece no painel, em **E-mails e Alertas → Últimos envios**.

### 5. Cadastrar os e-mails dos gestores

No painel, entre no **Modo Admin**, clique em **E-mails e Alertas**, preencha os e-mails e clique em **Salvar e-mails**.

O quadro também mostra:
- o prazo do mês e as datas dos alertas;
- quem está pendente;
- quem está sem e-mail;
- o histórico de envios.

### 6. Liberar o envio para os gestores

Para mandar e-mails a outras pessoas, o Resend exige um domínio verificado.

1. No Resend, vá em **Domains → Add domain** e informe o domínio do COREN-PE (ou um subdomínio, como `avisos.seudominio`).
2. A TI adiciona no DNS os registros que o Resend mostrar (SPF e DKIM).
3. Quando o domínio aparecer como **Verified**, rode:

```sql
update private.alerta_config set
  remetente      = 'PPA COREN-PE <ppa@seudominio>',   -- endereço do domínio verificado
  responder_para = 'asplaq@seudominio',               -- respostas dos gestores vão para cá
  painel_url     = 'https://endereco-do-painel',      -- botão "Abrir o painel" no e-mail
  email_teste    = null;                              -- desliga o modo teste
```

## Consultas úteis

```sql
-- Datas dos alertas dos próximos 12 meses
select * from private.ppa_calendario();

-- Quem receberia aviso hoje (sem enviar nada)
select gestor, email, jsonb_array_length(ies) as ies_pendentes from private.ppa_pendencias();

-- Histórico de envios
select * from private.alerta_log order by enviado_em desc limit 50;

-- Pausar ou retomar os alertas
update private.alerta_config set ativo = false;
update private.alerta_config set ativo = true;

-- Feriados (já vêm os de 2026 e 2027: nacionais, PE e Recife)
insert into private.feriados values ('2027-12-24', 'Véspera de Natal (ponto facultativo)');
delete from private.feriados where data = '2026-06-04';
```

## Observações

- Pontos facultativos como 24/12 e 31/12 não estão na lista. Se o COREN-PE não funcionar nesses dias, inclua-os como feriado: o prazo e os alertas se ajustam sozinhos.
- Se o envio de um dia falhar (por exemplo, com o Supabase fora do ar), aquele alerta não é reenviado depois. O próximo sai normalmente.
- Se o sistema cair e voltar no mesmo dia, rodar de novo não duplica: quem já recebeu o aviso daquele dia não recebe outra vez.
- O apelido de nome "Deiglison Santana" → "Deiglisson Santana" existe também no banco (`private.ppa_canon_gestor`). Se criar um novo em `GESTOR_ALIASES` no `index.html`, repita-o lá.
