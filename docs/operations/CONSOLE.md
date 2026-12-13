# Console local e integração com agentes

O console usa Python 3 com `curses`. Execute os comandos na raiz do repositório. O console é um cliente do canal de testes `sim`. Use uma instância isolada de desenvolvimento, com diretório de dados próprio e uma identidade de membro dedicada. **O token de sim permite representar usuários do canal.** Mantenha esse serviço em loopback e nunca compartilhe a chave com clientes de terceiros.

## Preparação

Incorpore os campos a seguir à configuração da instância de testes. Substitua o token por um valor aleatório privado e preserve as demais configurações do servidor.

```yaml
channels:
  sim:
    enabled: true
    bind: 127.0.0.1
    port: 8787
    token: "<segredo local>"
access:
  members: ["sim:console"]
```

Inicie a Supernova nessa instância. No terminal do cliente, forneça a mesma chave em `SN_SIM_TOKEN`. As variáveis opcionais `SN_USER` e `SN_SIM_PORT` têm os valores padrão `console` e `8787`. A identidade do membro deve corresponder a `sim:<SN_USER>`.

```sh
python3 scripts/console/tui.py
```

Use F2 para o [quadro](KANBAN.md), F3 para consultar modelos e F4 para rever as últimas respostas, inclusive tarefas em segundo plano. Use `/model` com a escolha indicada pelo servidor. PgUp e PgDn rolam a conversa. F10 ou `/sair` fecha o cliente. O histórico de edição fica em memória. Evite inserir credenciais no console. Fechar a interface não cancela uma tarefa já enviada.

## Agentes externos

Cada processo atende uma pessoa de confiança. As sessões têm chats separados e compartilham a identidade, o orçamento e a memória dessa pessoa. Use um membro com permissões mínimas. A ponte recusa comandos iniciados por barra. Os pedidos de texto podem acionar as ferramentas disponíveis ao membro. Não exponha a ponte à internet.

- `python3 scripts/console/bridge.py acp` fala [Agent Client Protocol v1](https://agentclientprotocol.com/protocol/v1/prompt-turn) pela entrada e saída padrão. Configure o editor para iniciar o processo com esse comando. Suporta `initialize`, `session/new` e `session/prompt`, com uma atualização de texto ao fim da resposta. O diretório do editor não é montado. Use uma lista vazia de servidores MCP.
- `python3 scripts/console/bridge.py a2a` serve [A2A 0.3](https://a2a-protocol.org/v0.3.0/specification/) em `127.0.0.1` na porta `SN_A2A_PORT` (8788 por padrão). Defina uma chave aleatória distinta de pelo menos 24 caracteres em `SN_A2A_TOKEN`. O cartão fica em `/.well-known/agent-card.json`. Envie `message/send` por JSON-RPC a `POST /a2a` com autorização Bearer. Reutilize o `contextId` recebido para continuar a conversa.

Os dois modos processam um pedido de texto por vez e mantêm até 512 sessões em memória até o fim do processo. Ainda não há cancelamento pelo protocolo, anexos, retomada após reinício ou streaming incremental.

## Imagem e vídeo no terminal

A geração depende de um [ComfyUI local](https://docs.comfy.org/development/comfyui-server/comms_routes) com os modelos já instalados. A porta padrão é 8188, configurável com `SN_COMFY_PORT`. Exporte em formato API dois fluxos de confiança, um para imagem e outro para vídeo. Em cada JSON, troque o valor integral de `inputs.text` de um único nó de prompt positivo por `{{prompt}}`. Inclua um nó que salve o arquivo final.

```sh
export SN_IMAGE_WORKFLOW="$HOME/fluxos/imagem.json"
export SN_VIDEO_WORKFLOW="$HOME/fluxos/video.json"
python3 scripts/console/tui.py
```

Use `/imagem uma árvore ao entardecer` ou `/video nuvens sobre uma montanha`. Consulte `/midia ID` para ver os nomes dos arquivos na pasta de saída do ComfyUI. Esses comandos são locais e manuais. O texto vai diretamente ao ComfyUI, fora do orçamento do modelo de conversa.

## Provedores adicionais

Adicione os provedores desejados ao mapa existente e configure os preços dos modelos segundo o orçamento da instância.

```yaml
providers:
  groq:
    provider: groq
    model: llama-3.3-70b-versatile
  deepseek:
    provider: deepseek
    model: deepseek-flash
```

Forneça `SUPERNOVA_PROVIDER_GROQ_API_KEY` ou `SUPERNOVA_PROVIDER_DEEPSEEK_API_KEY` no ambiente do servidor. O cliente usa as APIs de chat compatíveis com OpenAI da [Groq](https://console.groq.com/docs/openai) e da [DeepSeek](https://api-docs.deepseek.com/). Confira a disponibilidade de ferramentas e preços para o modelo escolhido antes de ativá-lo.
