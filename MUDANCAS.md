# Mudanças — Painel PPA 2025/2027 (17/12/2026)

1. **PIN fora do código.** O PIN `2026` não está mais no HTML. O PIN digitado é conferido pelo
   servidor (função `admin_check_pin`, ver `supabase/seguranca.sql`). Sem essa função, o modo
   admin abre e o servidor confere o PIN na primeira alteração; se recusar, o modo admin é encerrado.
2. **Botão "Carregar Exemplo de Evolução" removido.** Ele substituía a série mensal real por dados
   de demonstração, sem pedir confirmação.
3. **IEs compartilhadas contadas uma vez só.** A OE 05 / IE11 tem uma linha para cada gestor
   (Suzana Costa e Juliana Xavier). Totais, taxas, OKR e snapshots agora contam 101 IEs, não 102.
   As visões por gestor não mudam.
4. **Siglas de área.** `APLEN` passa a ser `ASPLEN` e `DFIN` passa a ser `DEFIN` (lista `AREA_ALIASES`). Novo quadro
   "Pendências de dados", visível só no modo admin: área "ATUALIZAR", siglas parecidas
   (se aparecerem), campos com duas áreas e IEs ativas sem portaria.
5. **FMEA sem penalizar SEI vazio.** O SEI está em branco em 99 das 102 linhas e subia a nota de
   Detecção de quase tudo. "Portaria parada em 2024" agora só vale quando não há portaria de 2025
   ou 2026. Com os dados locais: críticos 19 → 14, altos 12 → 16, moderados 9 → 2, baixos 50 → 58.
6. **Contadores sem número fixo** no HTML ("102", "42"): mostram "…" até carregar.
7. **Calibração FMEA segue a IE.** Agora é gravada pelo id da IE (`ID_<id>`) e não se perde
   quando a IE muda de gestor. Calibrações antigas continuam sendo lidas e passam para a nova chave
   na próxima edição.

# Auditoria de segurança (17/12/2026)

Método: cada campo de dados recebeu código malicioso e o painel foi aberto em todas as abas e modais
num navegador real. Antes, 8 campos executavam código; depois das correções, nenhum.

## Corrigido no painel (index.html)
1. **Injeção de código pelo campo área** (aba Mapa): a lista de áreas entrava sem tratamento num
   atributo `title`. Qualquer pessoa com acesso de escrita podia rodar código no navegador de quem
   abrisse o painel, inclusive para roubar o PIN.
2. **Injeção de código pela foto do gestor:** a foto era usada direto no `src` da imagem, e a
   importação de fotos por JSON aceitava qualquer texto que começasse com `data:image`. Agora só
   entra imagem embutida válida (PNG, JPEG, WEBP ou GIF em base64), na leitura do banco, na
   importação e na exportação.
3. **Botões quebrados ou exploráveis por nomes com `\` ou `"`:** os nomes de gestor, os ids e as
   chaves da FMEA dentro de `onclick` agora são codificados de forma segura (`jsArg`).
4. **Snapshots e calibrações da FMEA validados:** rótulo como texto curto, números como números,
   S/O/D só de 1 a 10.
5. **Exportação do "HTML Público":** um rótulo ou texto contendo `</script>` podia injetar código no
   arquivo exportado, e `$&` corrompia os dados. Os dois casos foram corrigidos.
6. **Bibliotecas externas com versão fixa e verificação de integridade (SRI):** Chart.js, html2pdf,
   Supabase (antes `@2`, que muda sozinho, agora `2.120.1`) e Font Awesome. Se o CDN for adulterado,
   o navegador recusa o arquivo.
7. **Tailwind sem script externo:** o `cdn.tailwindcss.com` (que não permite SRI e é desaconselhado
   em produção) foi trocado pelo CSS gerado e embutido (34 KB). Visual conferido em captura de tela.
8. **Política de segurança de conteúdo (CSP):** a página só carrega código do jsdelivr, só envia
   dados para o Supabase do painel e não aceita plugins, `<base>` nem formulários externos. Também
   não envia o endereço da página para outros sites (`referrer`).
9. **Limite de tentativas de PIN:** o painel mostra a mensagem de bloqueio do servidor.
10. **Modo admin encerra após 30 minutos sem uso.**

## Falta fazer no Supabase (`supabase/seguranca.sql`)
- **Parte 0:** diagnóstico, só leitura.
- **Parte 1:** PIN novo guardado com hash, numa área que a API não expõe, com bloqueio de 15 minutos
  após 10 erros.
- **Parte 2:** trocar a checagem do PIN em cada função `admin_*`.
- **Parte 3:** RLS ligada, leitura pública, escrita direta nas tabelas bloqueada.

## Riscos que continuam (dependem de decisão)
- **Os dados são públicos por desenho:** qualquer pessoa com o link (ou com a chave publicável, que
  aparece em qualquer site Supabase) lê todas as tabelas, inclusive as fotos. Se isso não puder,
  é preciso login de verdade (Supabase Auth).
- **Um PIN compartilhado não diz quem alterou o quê.** Login individual resolveria e daria trilha
  de auditoria.
- **Proteção contra clickjacking** (`frame-ancestors`) só funciona por cabeçalho HTTP de quem
  hospeda a página, não dentro do HTML.

# Busca universal (17/12/2026)

Barra de pesquisa no topo da página inicial. Ela procura em OE, IE, gestores, área, status, SEI, PAD,
portaria e no texto das iniciativas.
- **Sem acento e sem diferença de maiúsculas:** `fiscalizacao` acha "Fiscalização".
- **Trechos e várias palavras:** `fisc`, `suz`, `gestao participativa`. Cada palavra precisa
  aparecer em algum campo da iniciativa. Palavras como "de", "da" e "e" são ignoradas.
- **Por número:** `oe 2`, `OE02`, `objetivo 2`, `ie 5`, `IE05`, `oe 2 ie 5`, `oe 5 suzana`.
- **SEI, PAD e portaria com ou sem pontuação:** `663/2024` = `6632024`, `00242.128` = `00242128`.
- **Frase exata entre aspas:** `"primeiros passos"`.
- **Resultados em grupos** (Objetivos, Gestores, Iniciativas), com o termo destacado. A IE
  compartilhada aparece uma vez só, com todos os gestores.
- **Clique ou Enter abre o detalhe:** objetivo, gestor ou a própria IE (novo painel de IE).
- **Teclado:** `/` ou `Ctrl+K` vai para a busca, as setas navegam e `Esc` limpa.
- **CSS do Tailwind gerado de novo,** com as classes novas.

# Alertas por e-mail do preenchimento mensal (17/12/2026)

Passo a passo de instalação em **ALERTAS.md**. Script: **supabase/alertas.sql**.
- **Prazo:** último dia útil do mês, descontando os feriados nacionais, de PE e do Recife.
- **Avisos:** 5 dias úteis antes, 1 dia útil antes e no último dia, às 08:00. Só recebe quem
  ainda tem IE ativa sem atualização no mês. Envio pelo Resend, agendado no próprio Supabase
  (pg_cron + pg_net), sem servidor extra.
- **Data da última atualização** em cada IE (`atualizado_em`), gravada automaticamente ao salvar.
  Só trocar o gestor não conta como atualização.
- **Novo quadro "E-mails e Alertas"** no modo admin:
  - cadastro do e-mail de cada gestor;
  - prazo e datas dos avisos do mês;
  - quem está pendente ou sem e-mail;
  - botão "Confirmar mês" para quando não houve mudança a salvar;
  - histórico dos envios.
- **Os e-mails ficam em área privada do banco.** A API pública não lê; só o modo admin, com PIN.
  Eles somem da tela ao sair do modo admin e não entram na exportação pública.
- **Correção:** chamar uma função que ainda não existe no Supabase não derruba mais o modo admin.
  A mensagem de erro citava "p_pin" e era confundida com PIN recusado.

# Cabeçalho, aba Análises (com PMO e PMI) e KPIs expansíveis (18/12/2026)

- **Cabeçalho maior,** com subtítulo e 4 indicadores de todo o PPA (sem filtros):
  - execução efetiva e ritmo;
  - tamanho do portfólio (IEs, OEs, gestores e IEs em aberto);
  - mês do ciclo 2025–2027 e desvio entre execução e tempo decorrido;
  - prazo da atualização do mês, com dias úteis restantes e, quando houver dados, quantas IEs já foram atualizadas.
- **Aba única "Análises":** central com um cartão para cada análise e uma barra para trocar de
  análise. Reúne Análise das OEs, Evolução Mensal, Matriz Gestor × OE, OKR, FMEA, PMO e PMI.
- **Nova Análise PMO (saúde do portfólio):**
  - ritmo por OE e por área, comparando a execução efetiva com o tempo decorrido do ciclo;
  - carga por gestor e sobrecarga;
  - IEs paradas;
  - pendências de cadastro (portaria, PAD, SEI, área).
- **Nova Análise PMI (PMBOK):**
  - nota de 0 a 100 por IE em 7 áreas de conhecimento: Integração, Escopo, Cronograma, Riscos,
    Recursos, Comunicações e Partes interessadas;
  - gráfico radar, mapa de calor OE × área e lista das IEs abaixo de 50;
  - Custos, Qualidade e Aquisições aparecem como "sem dados".
- **Caixas de KPI clicáveis:** cada caixa abre um painel com:
  - a distribuição por OE, área e gestor;
  - destaques do tipo de caixa;
  - a tabela completa das IEs.

  O painel respeita os filtros da aba, e cada linha abre o detalhe da IE.
- **Feriados no navegador:** lista igual à de `supabase/alertas.sql`, usada para calcular o prazo
  mostrado no cabeçalho. Mantenha as duas listas iguais.

## Ajustes visuais de consistência (18/12/2026)

O diagrama do **Mapa de Conexões** não foi alterado.

- **Cores de status iguais em todo o painel.** A Matriz Gestor × OE agora usa as mesmas cores das caixas de KPI: concluída em verde (verde claro quando parcial), em andamento em azul, não iniciada em âmbar e cancelada em vermelho claro. A legenda acompanha.
- **Uma só régua de taxa efetiva** (a mesma da OKR): ≥ 70% verde, 40–69% âmbar, < 40% vermelho. Vale para o selo "Efetiva" dos cards de gestor, os cards de OE e as barras do gráfico "Eficiência real", que ganhou legenda. Quem só tem IEs canceladas mostra "Efetiva: —" em cinza, em vez de um 0% verde.
- **Visão em grade dos gestores.** Botões "Lista | Grade" ao lado de "Ordenar". A grade mostra 3 cards por linha (1 no celular), com a mesma altura; o card aberto ocupa a linha inteira. A escolha fica salva no navegador.
- **Número da IE sem ponto final** nas telas, no drawer, nos avisos e nos modais (ex.: "IE01." aparece como "IE01"). A busca continua aceitando as duas formas.
- **Ícones das abas** em Font Awesome, no lugar dos emojis.
- **Títulos dos gráficos** da Análise das OEs sem caixa alta, e subtítulos do cabeçalho da matriz com contraste legível.
- Botões "Expandir" e "Recolher" mais curtos, para a barra caber em uma linha.

## Login por usuário e senha, cadastro de usuários e histórico de alterações (18/12/2026)

O PIN compartilhado foi substituído por login individual. Cada pessoa entra com o seu usuário e a sua senha, e tudo o que ela altera fica registrado com o nome dela.

### Instalação (uma vez)

1. No Supabase, abra **SQL Editor → New query**, cole todo o `supabase/usuarios.sql` e clique em **Run**. O script não tem nada para preencher.
2. Publique o novo `index.html` onde o painel fica hospedado.
3. Entre com o usuário `luiz.pereira`. A senha é o PIN atual: o script copia o PIN já guardado (com hash), sem que ele apareça em lugar nenhum.

A partir daí, o PIN sozinho não abre mais a edição, e a troca de senha passa a ser feita em **Minha conta**.

### Como funciona

- **Entrar**: o botão do cabeçalho virou "Entrar". Depois do login, ele mostra o seu nome e abre o menu com **Minha conta**, **Usuários**, **Histórico de alterações** e **Sair**.
- **Perfis**:
  - **Editor**: altera o planejamento (IEs, gestores, fotos, retratos mensais, FMEA, e-mails e alertas).
  - **Administrador**: faz o mesmo e também cadastra pessoas e vê o histórico.
- **Usuários** (só administradores):
  - Cadastra nome, login (sugerido a partir do nome, ex.: maria.silva), perfil e uma senha provisória gerada pelo painel.
  - A senha provisória aparece uma única vez, com botão de copiar. No primeiro acesso, o painel exige que a pessoa defina uma senha pessoal antes de editar.
  - Na lista dá para mudar nome e perfil, desativar ou reativar o acesso e redefinir a senha.
  - Ninguém é apagado, para preservar o histórico.
  - Um administrador não consegue tirar o próprio acesso, e o painel sempre mantém pelo menos um administrador ativo.
- **Histórico de alterações** (só administradores):
  - Mostra quem alterou o quê e quando, com o valor anterior e o novo de cada campo. Exemplo: "Status: CONCLUÍDO → EM ANDAMENTO".
  - Inclui entradas no painel, cadastros, mudanças de perfil e redefinições de senha.
  - Dá para filtrar por pessoa e buscar por IE, gestor ou texto.
  - O registro é feito pelo próprio banco (gatilhos), então vale para qualquer alteração. O que não passa pelo painel (ex.: rotinas automáticas) aparece como "Sistema".
- **Senhas**:
  - De 10 a 72 caracteres, com letras e números, guardadas com hash (bcrypt).
  - Depois de 8 tentativas erradas num mesmo usuário, o login dele fica bloqueado por 15 minutos.
  - Trocar a senha encerra as outras sessões abertas daquela pessoa.
- **Sessão**:
  - Dura até 12 horas e cai após 2 horas sem uso no servidor (30 minutos sem uso na tela).
  - Desativar uma pessoa ou mudar o perfil dela encerra a sessão na hora.
  - O que o navegador guarda é só um código de sessão, nesta aba; a senha não fica salva.
- A cópia "HTML público" continua sem login nem edição.

## Favicon e cabeçalho mais limpo (18/12/2026)

- **Favicon**: o símbolo da ASPLAQ num quadrado branco, no próprio `index.html` (não precisa de arquivo extra). Também vale como ícone ao salvar o painel na tela inicial do celular.
- **Logos empilhadas**: COREN-PE em cima e ASPLAQ embaixo, num cartão branco só, separadas por uma linha. No celular elas ficam lado a lado para não ocupar a tela.
- As duas logos foram recortadas (tinham uma margem transparente grande) e ficaram mais leves. **Publique também os novos `logo_coren.png` e `logo_asplaq.png`**, junto com o `index.html`.
- **Menos repetição**: saiu a linha "ASPLAQ · Inteligência Estratégica" (a logo já diz isso), o subtítulo ficou mais curto e o contador "fotos salvas" só aparece para quem está logado.
