# Instalar a Supernova

Este guia leva uma máquina Linux vazia a uma Supernova rodando, com o computador das agentes isolado. É para quem sabe abrir um terminal e seguir passos, mesmo sem conhecer a Supernova por dentro.

Foi escrito para ser lido também com leitor de tela: sem tabelas, um passo por item, e cada comando num bloco próprio. O instalador segue a mesma regra: texto simples, uma pergunta por linha, e cada pergunta diz o padrão.

## O que você precisa

- Uma máquina com Debian ou Ubuntu, processador amd64 ou arm64.
- O Docker Engine 28 ou mais novo, com o Docker Compose 2.33.1 ou mais novo. O guia oficial está em https://docs.docker.com/engine/install/
- O seu usuário no grupo docker. Se não estiver, o instalador diz o comando.
- Pelo menos 10 GB livres no disco do Docker.
- Memória: com 8 GB, o computador das agentes tem 4 vagas, isto é, 4 pessoas usando o computador ao mesmo tempo. Com menos memória, menos vagas. Com menos de 3 GB, o computador fica desligado, e as agentes só conversam.
- Poder usar sudo. O instalador mostra cada comando com sudo, explica e pergunta antes de rodar.

Em outros sistemas, veja a seção Outros sistemas, no fim.

## As chaves, antes de começar

Tenha à mão:

- A chave da API do provedor do modelo das agentes: Gemini, Mistral, OpenAI ou Anthropic.
- O canal onde as pessoas vão conversar, pelo menos um:
  - Telegram: um bot criado com o @BotFather. O instalador explica como.
  - Discord: um bot criado no portal de desenvolvedores. O instalador explica como, e o convite para o servidor está em docs/operations/DISCORD.md.
  - WhatsApp: um número só para a agente, num chip próprio. O pareamento é feito depois da instalação, pelo guia docs/operations/WHATSAPP.md.
- Opcional: uma chave da Perplexity ou do Gemini, para a memória de conversas antigas.
- Opcional: uma chave do Gemini, para ler áudios, vídeos e documentos. Se o provedor das agentes já for o Gemini, a mesma chave serve.
- Opcional: um túnel do Cloudflare num domínio seu, para a tela do computador ter endereço fixo. Sem ele, a tela usa um túnel temporário gratuito, com um endereço que muda a cada reinício.

O instalador confere cada chave com uma chamada pequena, que não gera texto e não custa nada. Uma chave errada aparece com o motivo, e a pergunta volta.

## Baixar e conferir o instalador

O instalador e o arquivo de conferência ficam na página de cada versão, no GitHub. Troque X.Y.Z pela versão que vai instalar.

```sh
curl -fsSLO https://github.com/manelsen/supernova/releases/download/vX.Y.Z/instalar.sh
curl -fsSLO https://github.com/manelsen/supernova/releases/download/vX.Y.Z/SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS
```

A última linha deve dizer que o instalar.sh está OK. Antes de rodar, leia o instalador:

```sh
less instalar.sh
```

## Só conferir a máquina

Para saber se a máquina serve, sem mudar nada:

```sh
bash instalar.sh detectar
```

Cada falta vem com o que fazer.

## Instalar

```sh
bash instalar.sh
```

O instalador faz, nesta ordem:

1. Confere a máquina.
2. Instala o gVisor, que isola o computador de cada pessoa do resto da máquina. Mostra os comandos, explica e pergunta antes de rodar. Depois confere que o gVisor funciona.
3. Instala o firewall dos computadores: um script em /usr/local/sbin/supernova-firewall e uma unidade do systemd que o roda a cada boot, depois do Docker. Mostra os dois arquivos e os comandos, e pergunta antes. Depois confere que um computador de teste não alcança a máquina.
4. Cria a pasta /opt/supernova, se ela não existir, com sudo e perguntando antes.
5. Baixa a versão, confere o sha256 e baixa a imagem da Supernova.
6. Faz as perguntas: provedor e modelo, canais, memória, leitura de mídia e o túnel da tela.
7. Mostra o resumo do que vai ligar e pergunta se pode subir. Sem um sim, nada é gravado e nada sobe.
8. Grava o supernova.yaml, sem chave nenhuma, e o .env, com as chaves, que só o seu usuário lê.
9. Sobe a Supernova e espera ela ficar pronta.
10. Mostra o código de acesso do primeiro admin.

Se você responder não ao gVisor ou ao firewall, a instalação segue com o computador das agentes desligado, e diz por quê. Para ligá-lo depois, rode o instalador de novo.

## O primeiro admin

A instância nasce como grupo fechado: só conversa quem um admin liberar. O instalador termina mostrando um código parecido com SN-ABCD-EF23.

Mande esse código ao bot numa conversa privada, em qualquer canal ligado. Quem mandar primeiro vira admin. O código vale 30 minutos e uma vez só. Num grupo, ele não vale.

Se o prazo passar, gere outro:

```sh
bash /opt/supernova/instalar.sh codigo
```

Depois que há um admin, não há mais código de primeiro admin. Para outra pessoa entrar, um admin manda ao bot:

```text
/acesso codigo
```

O bot responde com um código de membro, que vale 30 minutos e uma vez. Para um código de admin:

```text
/acesso codigo admin
```

## Atualizar

```sh
bash /opt/supernova/instalar.sh atualizar
```

Sem versão, vai para a última publicada. Para uma versão específica:

```sh
bash /opt/supernova/instalar.sh atualizar 1.2.4
```

O instalador baixa e confere a versão nova, para a Supernova, guarda os dados e os computadores das pessoas em /opt/supernova/backups, sobe a versão nova e espera ela ficar pronta. Se ela não ficar pronta, volta sozinho à versão anterior, com os dados de antes. Ficam os 3 últimos backups.

O mesmo comando também pode ser rodado como /opt/supernova/supernova atualizar.

## Instalar sem perguntas

Para automação, as respostas vão num arquivo, uma por linha, no formato NOME=valor. O Docker lê o arquivo; ele nunca é executado. Guarde-o como o .env: ele tem as chaves.

```sh
bash instalar.sh --respostas respostas.env
```

Um exemplo, com o Gemini e o Telegram:

```sh
INSTALAR_PROVEDOR=gemini
INSTALAR_CHAVE=sua-chave-do-gemini
INSTALAR_TELEGRAM=123456:token-do-bot
INSTALAR_SUDO=sim
INSTALAR_CONFIRMO=sim
```

As respostas possíveis:

- INSTALAR_PROVEDOR: gemini, mistral, openai ou anthropic. Padrão: gemini.
- INSTALAR_MODELO: o modelo. Padrão: o do provedor.
- INSTALAR_CHAVE: a chave da API do provedor. Obrigatória.
- INSTALAR_TELEGRAM: o token do bot do Telegram.
- INSTALAR_DISCORD: o token do bot do Discord.
- INSTALAR_WHATSAPP: sim, para ligar o WhatsApp.
- INSTALAR_MEMORIA: nao, perplexity ou gemini. Padrão: nao.
- INSTALAR_MEMORIA_CHAVE: a chave da memória. Com gemini, a do provedor serve se ele for o Gemini.
- INSTALAR_GEMINI: uma chave do Gemini para ler mídia, se o provedor não for o Gemini.
- INSTALAR_TELA: temporaria ou fixa. Padrão: temporaria.
- INSTALAR_TELA_TOKEN e INSTALAR_TELA_ENDERECO: o token do túnel do Cloudflare e o endereço, começando com https://, para a tela fixa.
- INSTALAR_COMPUTADOR: nao, para deixar o computador das agentes desligado.
- INSTALAR_SUDO: sim, para os passos com sudo rodarem sem perguntar. Sem ele, nada roda com sudo, e o computador fica desligado se precisar deles.
- INSTALAR_CONFIRMO: sim. É o sim do resumo: sem ele, nada é gravado e nada sobe.
- INSTALAR_CONFERIR: nao, para não conferir as chaves. Só para testes.

Pelo menos um canal é obrigatório. O que estiver errado aparece de uma vez, pelo nome da variável.

## Onde fica cada coisa

- /opt/supernova/supernova.yaml: a configuração, sem chaves. Para mudar algo, edite e rode docker compose up -d na pasta.
- /opt/supernova/.env: as chaves e os segredos dos serviços. Só o seu usuário lê. Guarde uma cópia em lugar seguro: sem a SUPERNOVA_COFRE_KEY, as senhas guardadas pelas pessoas se perdem.
- /opt/supernova/backups: os backups das atualizações.
- /opt/supernova/versoes: cada versão baixada, conferida. É de lá que a atualização volta.
- /opt/supernova/instalar.sh: o instalador da versão instalada, para os comandos de depois.

## Quando algo dá errado

Ver o que a Supernova diz, na pasta /opt/supernova:

```sh
docker compose logs supernova
```

Ver os serviços:

```sh
docker compose ps
```

O computador das agentes e o firewall têm o próprio guia: docs/operations/COMPUTADOR.md.

## Outros sistemas

O instalador cobre Debian e Ubuntu, porque o gVisor e o firewall mudam de um sistema para outro. Em outro sistema, instale à mão:

1. O Docker e o gVisor, pelos guias oficiais.
2. O firewall dos computadores, pelo docs/operations/COMPUTADOR.md.
3. A Supernova, pelo DEPLOY.md.
