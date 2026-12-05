# PRD-W, relatório de execução

Execução de W-00 a W-09 em 29/11/2026, na PR #120, a partir do master
`801ed50`. Falta a W-10, o piloto manual, que é do mantenedor. A linha de
base está em [`PRD-W-base.md`](PRD-W-base.md).

## O que ficou pronto

- **W-01, release.** O `release.yml` substitui o `docker.yml`. Numa tag
  `vX.Y.Z`, ele publica `supernova`, `supernova-computador`,
  `supernova-despachante` e `supernova-saida`, para amd64 e arm64. Abre a
  página da versão com o `docker-compose.yml` fixado por versão e digest,
  o pacote com os arquivos que o compose monta, o `instalar.sh` e o
  `SHA256SUMS`. Em PR e em `workflow_dispatch`, constrói e monta sem
  publicar. Os builds arm64 das quatro imagens passaram no CI desta PR.
- **W-02 e W-03, a máquina.** `instalar.sh detectar` confere sistema,
  processador, Docker 28+, Compose 2.33.1+, gVisor, KVM, memória (vagas),
  disco e portas. `instalar.sh preparar` instala o gVisor pelo repositório
  oficial e o firewall dos computadores, como script e unidade do systemd
  que rodam a cada boot. Cada passo mostra os comandos e os arquivos,
  pergunta, roda e confere: o `dmesg` em runsc, as regras, e um
  contêiner de teste numa ponte `brc-` sem alcançar a máquina.
- **W-04 e W-05, as perguntas.** Rodam dentro da imagem publicada, como o
  usuário da máquina, vendo só a pasta da instalação e sem socket do
  Docker. Cobrem provedor e modelo, canais, memória, mídia e o túnel da
  tela. Cada chave é conferida com uma chamada que não gera texto. Depois
  vêm o resumo e um sim explícito. Só então são gravados o
  `supernova.yaml`, sem chaves e em grupo fechado sem admin, e o `.env`,
  em modo 600, criado já fechado. Quem sobe os serviços e espera o
  `/health/ready` é o `instalar.sh`.
- **W-06, o primeiro admin.** O código de acesso `SN-XXXX-XXXX` vale 30
  minutos e uma vez, e só o hash dele fica guardado. Só vale em conversa
  privada, e o ator de acesso resgata um código de cada vez. O instalador
  mostra o primeiro código e recusa outro se já houver admin. Depois
  disso, os códigos saem por `/acesso codigo [membro|admin]`.
- **W-07, sem perguntas.** `instalar.sh --respostas arquivo`. O arquivo
  vai às perguntas por `--env-file` e nunca é executado como shell. Valem
  as mesmas regras e a mesma conferência. O smoke test do CI
  (`instalar.yml`) instala num runner limpo até o `/health/ready` e o
  código do primeiro admin, e passou.
- **W-08, atualizar.** `instalar.sh atualizar [versão]`, que também roda
  como `/opt/supernova/supernova atualizar`. Faz backup dos volumes do
  compose e dos computadores em `.tar.zst` e mantém os 3 últimos. Se a
  versão nova não fica pronta, volta aos arquivos e aos dados de antes.
- **W-09, guia e limpeza.** O guia
  [`operations/INSTALAR.md`](../operations/INSTALAR.md), em português e
  sem tabelas, tem um teste que confere cada comando, opção, resposta e
  comando de chat citado. O wizard antigo (`wizard.gleam`,
  `wizard_main.gleam`, a FFI e os testes) e o CLI de `scripts/quickstart/`
  foram apagados. `make configure` e `bin/supernova configure` passam a
  fazer as perguntas novas.

## Escolhas do executor, para o mantenedor vetar

Nada disto estava decidido na PRD. Escolhi o mais simples e deixo aqui:

1. **Disco mínimo: 10 GB livres** no diretório do Docker. Abaixo disso, a
   instalação para.
2. **Firewall persistente** por um script em
   `/usr/local/sbin/supernova-firewall` e uma unidade do systemd depois
   do `docker.service`, e não pelo `iptables-persistent`: este salvaria
   também as regras do próprio Docker e as restauraria antes dele.
3. **A conferência do firewall** tenta abrir, de um contêiner numa ponte
   `brc-`, uma porta da máquina que escuta em todas as interfaces. Sem
   nenhuma porta assim, a conferência fica pelas regras.
4. **Chaves conferidas sem gastar**, com estas chamadas: ler o modelo
   (Gemini, Anthropic, OpenAI, Mistral), `getMe` no Telegram,
   `/users/@me` no Discord e a lista de modelos do Gemini. Na Perplexity,
   um embedding vazio, que a API recusa depois de aceitar a chave. Nenhuma
   delas gera texto, então nenhuma é chamada de LLM fora do ledger. O
   **token do túnel** é conferido só pelo formato: não é chave de API, e o
   cloudflared recusa um token errado.
5. **O túnel com domínio próprio** usa um túnel gerido no painel do
   Cloudflare (serviço `cloudflared-token`, token no `.env`), e não o
   arquivo de credenciais do piloto. **O túnel temporário** é o
   `cloudflared-temporario`. O despachante pergunta o endereço a ele a cada
   tela e só aceita `*.trycloudflare.com`. Os dois apontam só para o
   servidor de telas, que só serve `/tela/*`. O serviço `cloudflared` do
   piloto ficou como estava.
6. **O nome "código de acesso"**, e não "código de pareamento", porque
   `/parear` já é o pareamento do WhatsApp. O comando é `/acesso codigo`,
   e o padrão é membro.
7. **Os modelos padrão de cada provedor** são os do
   `supernova.yaml.example`.
8. **O teto do dia** (US$ 5), os orçamentos e as capacidades do YAML
   gerado também vêm do exemplo.
9. **No smoke test, o computador fica desligado.** Ligado, ele exigiria
   construir as quatro imagens e instalar o gVisor no runner. A detecção,
   a pasta, as perguntas sem perguntas, a subida, o `/health/ready` e o
   código são exercitados de verdade. O gVisor e o firewall, só com
   comandos falsos.
10. **O `instalar.sh` tem três botões só para teste**: `INSTALAR_PACOTE`,
    `INSTALAR_SEM_PULL` e `INSTALAR_CONFERIR=nao`. O
    `SUPERNOVA_TELEGRAM_BASE_URL` passou a valer, como o `base_url` do
    YAML, para o smoke test usar um Telegram falso no loopback do
    contêiner. Serve também a um Bot API próprio.

## Achados no caminho

- O compose não passava `SUPERNOVA_PERPLEXITY_API_KEY` à Supernova: a
  memória com a Perplexity não lia a chave no Docker. Corrigido.
- Entradas rodadas na imagem com `-eval 'modulo:main()'` não sobem as
  aplicações (YAML, HTTP). É preciso usar
  `supernova@@main:run(modulo)`. O smoke test achou isso no código do
  primeiro admin.
- O build incremental local não repete avisos de módulos já compilados.
  O build de verificação precisa ser limpo, como no CI.
- Na mensagem do commit `78e4075`, a falha do teste novo (resumo sem o
  nome do bot) foi conferida depois do commit, desfazendo a correção: o
  teste falha sem ela (Failed: 1, Passed: 19).

## O que falta

- **W-10**, o piloto manual numa máquina limpa, seguindo só o guia e, se
  possível, com leitor de tela.
- **A primeira tag.** Nada foi publicado. O `release.yml` só roda de
  verdade numa tag criada pelo mantenedor, e a W-01 pede um
  `workflow_dispatch` sem publicar depois do merge: o gatilho já existe.
- **O gVisor em arm64** foi visto só pelo build das imagens. Instalar e
  rodar em arm64 fica para o piloto.
- **O guia em inglês e o DEPLOY.md** ainda descrevem a instalação à mão
  com o código-fonte. Eles apontam para o guia novo, mas não foram
  reescritos.

## Commits

```text
d68167d docs: PRD-W, linha de base
08eddbf ci: publica todas as imagens na tag
dd30bae feat(instalar): detecção do ambiente
60e134f feat(instalar): gVisor e firewall
f3a7a38 fix(instalar): avisos do shellcheck
0581511 feat(wizard): perguntas acessíveis
7e6ac83 feat(despachante): vagas pelo ambiente e túnel temporário
938d328 feat(wizard): resumo e primeira subida
8a61fc8 test(instalar): o script roda dentro da pasta do teste
db6715e feat(acesso): primeiro admin por código
17761e4 feat(instalar): modo não interativo
190393e test(instalar): o teste de instalação cria a pasta antes
78e4075 fix(instalar): as entradas na imagem sobem as aplicações antes
275e86e fix(config): sem atualização de registro redundante
c580396 feat(instalar): atualizar com backup
```

Mais o commit da W-09, `docs: guia de instalação`.
