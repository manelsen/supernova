# Delegar um objetivo

Em uma conversa privada, peça à Supernova que delegue uma pesquisa ou uma redação. Por exemplo, “Use a ferramenta tarefa para delegar uma pesquisa sobre a história do café em Minas Gerais. Peça fontes.” O modelo decide se vai chamar a ferramenta.

## Contrato de tarefa

```json
{"acao":"delegar","objetivo":"Pesquise a história do café em Minas Gerais e cite as fontes consultadas."}
```

O campo `objetivo` aceita até 2.000 caracteres. Escreva o objetivo completo. O subagente recebe esse texto e suas próprias instruções. O histórico da conversa principal fica de fora. A pessoa recebe o resultado na conversa de origem pelo mecanismo normal de tarefas. Para consultar ou cancelar, peça ao agente para usar `{"acao":"listar"}` ou `{"acao":"cancelar","id":1}` com o número retornado.

- O papel precisa de `tarefa`. A ação `iniciar` continua executando uma única ferramenta. A ação `delegar` executa um objetivo com um contexto separado e o modelo da conversa.
- Somente uma mensagem humana no privado pode iniciar uma delegação. Uma resposta de tarefa não pode iniciar outra delegação. O subagente só pode usar as ferramentas `web_search` e `web_fetch` que estiverem disponíveis e autorizadas para o papel. Sem elas, pode trabalhar com o texto fornecido. Não inclua segredos no objetivo.
- Cada chamada de modelo passa pela admissão e cobrança da pessoa. A contagem soma entrada e saída de cada rodada, com estimativa do executor quando o provedor omite o uso. O tempo limite é de cinco minutos. O lote de tarefas em andamento continua limitado a sete por pessoa. O resultado entregue pode ser abreviado pelo registro de tarefas.
- Uma resposta vazia ou uma recusa de orçamento falha. A conclusão indica que o modelo devolveu texto. A exatidão do conteúdo precisa ser conferida.

A API antiga de projetos continua recebendo resultados externamente. Ela não tem autoridade implícita para iniciar chamadas de modelo. A delegação pelo chat usa o processo supervisionado da tarefa, que também controla cancelamento e prazo.
