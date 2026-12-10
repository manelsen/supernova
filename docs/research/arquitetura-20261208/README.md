# Levantamento de arquitetura, 08/12/2026

Base do item 1 de [`PENDENCIAS.md`](../../PENDENCIAS.md): onde o núcleo encosta em efeito colateral, e quanto dos adaptadores é lógica pura. Feito sobre a `master` em `8ba63aa` (304 módulos, 92,5 mil linhas, 4.603 funções).

## Como foi medido

Três réguas, cruzadas:

1. **Script** (`grafo.py`, `funcoes.py`): imports entre áreas e pureza por função. Uma função é impura na origem quando é `@external` de efeito ou chama direto processo, ator, arquivo, ambiente, rede ou log; a impureza se propaga pelas chamadas, dentro do módulo e entre módulos. É feito de expressões regulares e erra: não vê efeito em função passada como valor, conta como chamada uma variável de padrão de `case` que tenha nome de função do módulo, e a lista de 28 `@external` tratados como puros foi feita pelo nome, sem ler o Erlang.
2. **Modelo decisório** (`snap3.py`, `snapfn.py`): o `subq-snap-1.3` recebe o módulo inteiro e um checklist de seis condições de função pura, e responde por módulo e por função. Vê um arquivo por vez: a impureza que vem de outro módulo ele não enxerga.
3. **Modelo gerador** (`varrer.py`): o `deepseek-v4.1-flash` escreve uma ficha por módulo (`fichas.jsonl`): camada, efeitos, casos de mistura e como separar. É opinião de modelo; a camada "mixed" dele é generosa demais.

`snap.py` e `snap2.py` são as duas primeiras tentativas de pergunta ao Snap, sem checklist; ficam como registro do que não funcionou.

## O que saiu

**Imports entre áreas** (`grafo.json`): `core` importa `llm` 29 vezes, `tools` 22 e `channel` 4; `channel` importa `adapters` 12; `self` importa `adapters` 1.

**Pureza por função no núcleo** (`fn_cruzado.json`: só o que script e Snap dizem juntos):

| Onde | Funções | Impuras | Puras |
|---|---|---|---|
| módulos `pure` e `types` | 305 | 0 | 302 |
| módulos `actor` | 297 | 247 | 49 |
| módulos soltos (47) | 544 | 263 | 256 |

Os soltos com mais funções impuras: `closed_group/runtime` (39), `executor` (33), `closed_group/global` (23), `session/server` (20), `blackboard` (13), `sub_agent` (12), `tool_registry` (12). Das 510 funções impuras do núcleo, 203 chamam ator direto, 187 chamam outra função impura do mesmo módulo e 101 chamam outro módulo.

**Lógica pura nos adaptadores**: em `adapters`, `tools`, `llm` e `channel`, 1.040 de 1.751 funções são puras. Os maiores bolsões: `discord_rest` (86 de 106), `telegram` (74 de 102), `whatsapp_adapter` (51 de 64), `mcp` (48 de 76). Tradução de formato é pura e pertence ao adaptador: a planilha não separa tradução de regra de domínio.

## Quanto confiar

- Por módulo, Snap com checklist e DeepSeek concordam em 298 de 304. Nas seis divergências, lidas uma a uma, o Snap tinha razão em cinco.
- Por função, Snap e script concordam em 3.982 de 4.143 (96%). As 161 em disputa não foram lidas.
- Onde os dois modelos concordavam contra o script (6 módulos), o script estava errado em 5; o sexto (`adapters/direct_routers`, que chega a `erlang:unique_integer` três módulos adiante) depende da definição.
- Onde as três réguas concordam e erram juntas, ninguém viu.

## Para repetir

Os scripts trazem caminhos da máquina onde rodaram (`~/git/supernova`, e `~/git/asgard-rules/lab` para ler a chave da SubQ de um arquivo fora do git). `varrer.py` chama o `pi` com o DeepSeek do OpenCode Go, sem ferramentas e numa pasta vazia.
