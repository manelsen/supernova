# Que memória combina com a Supernova?

Pesquisa de 13 de dezembro de 2026. **Eu começaria pelo [Mnemon](https://arxiv.org/abs/2609.36059)**. O histórico por pessoa continua sendo a fonte. A cada pergunta, a agente escolhe um conjunto pequeno de falas datadas, com autoria e indicação do que ainda vale. O **[Hindsight](https://arxiv.org/abs/2512.12818)** orienta a separação entre o que a pessoa disse, o que a agente fez, o que ela consolidou e o que ela acredita. Uma habilidade aprendida pertence a uma quinta categoria prática, o procedimento reutilizável.

Por exemplo, a pessoa diz “treino às 7h”, a agente sugere “e se fosse às 6h?” e depois a pessoa avisa “mudei o treino para as 8h”. Para marcar o próximo treino, vale 8h. Se ela perguntar pelo horário antigo, vale 7h. O horário das 6h continua sendo uma sugestão da agente. Se a mudança era do treino do Paulo, o compromisso da pessoa continua às 7h.

## O que já funciona

O [relatório da PRD-M](../relatorios/PRD-M.md) registrou que a lista curta do Decider continha evidência para 59 de 60 perguntas respondíveis na amostra do LongMemEval S. O mesmo relatório registra 24 de 24 fatos na bancada local. A primeira medida verifica se a evidência chegou à seleção. A segunda vem de uma bancada pequena. Nenhuma delas mede se a agente percebe que um fato mudou ou se teve o bom senso de ficar calada.

Hoje [lembrar](../../src/supernova/memory/recall.gleam) combina similaridade vetorial e palavras, pede uma decisão sobre os trechos e devolve até três. O [porteiro](../../src/supernova/memory/gate.gleam) decide se vale buscar. A [reflexão](../../src/supernova/self/reflection.gleam) já separa experiências do diálogo bruto. A estrutura existente permite experimentar os princípios dos artigos sem acrescentar um servidor de grafos nem uma chamada de LLM por mensagem.

## Por que começar pelo Mnemon

O [artigo, seções 4 a 7](https://arxiv.org/html/2609.36059v1), divide o trabalho entre um planejador, um modelo decisório (Jev) e regras que limitam o que chega ao gerador. A etapa de consolidação cria linhas do tempo e históricos de valores ligados às fontes. A Supernova já tem as falas, a busca e um decisor. Dá para avaliar a seleção e a validade das evidências antes de pagar por um planejador ou por consolidação contínua.

Com o GPT-4.1-mini na resposta, o artigo relata 83,8% no LongMemEval-S. A consolidação acrescentou 4,4 pontos nesse teste. Nas avaliações relatadas, ela multiplicou o custo por pergunta por 1,17 a 1,37. Os autores usaram os conjuntos durante o desenvolvimento, fizeram uma execução por configuração e dependem de um modelo proprietário diferente do Decider da Supernova. Os números são motivos para testar, sem previsão de acerto em português. Os 59/60 da bancada local medem outra etapa.

Também pesa o [estudo sobre custo de operação](https://arxiv.org/abs/2608.11879). Com dois modelos e até 400 turnos simulados, o ponto em que uma memória sai mais barata que reenviar a conversa dependeu tanto do modelo quanto da estratégia. A primeira comparação local precisa manter fixos o gerador, as conversas, o limite de contexto e o orçamento de chamadas.

## Alternativas e complementos

| Estudo | Ideia útil | Decisão para a Supernova |
| --- | --- | --- |
| [Hindsight](https://arxiv.org/abs/2512.12818) | Separar evidência, experiência, observação consolidada e opinião da agente. | Usar como desenho de referência. Manter a autoria e a fonte de cada lembrança. Uma hipótese da agente não vira preferência confirmada da pessoa. |
| [RD-Forget](https://arxiv.org/abs/2609.10263) | Distinguir arquivo e evidência usada agora. Uma atualização substitui um valor no mesmo assunto e escopo. | Preservar a versão anterior para consultas históricas. Uma correção nunca revoga, por mera semelhança, outro fato. Apagar a pedido continua sendo uma operação separada. |
| [Reconsider](https://arxiv.org/abs/2610.09470) | Decidir entre adaptar a resposta, mencionar, perguntar e não usar. | Checar autoria, validade e permissão antes de revelar algo. O experimento usou cenários com evidência já fornecida e juízes LLM. Não avaliou a busca. |
| [Stashbird](https://arxiv.org/abs/2609.34242v2) | Ligar o que foi derivado aos episódios originais. | Ao corrigir, substituir só a relação afetada. Ao apagar, retirar o que perdeu toda a sustentação. O teste de reconciliação fixa previamente as decisões semânticas. |
| [Agent Workflow Memory](https://arxiv.org/abs/2409.07429) | Reutilizar procedimentos úteis em tarefas futuras. | Guardar rotinas inspecionáveis por pessoa, recuperadas sob demanda. Um procedimento descreve passos. Cada ação continua sujeita às permissões do turno. Os resultados do artigo são de navegação web. |
| [MAGMA](https://arxiv.org/abs/2601.03236) e [SodaMem](https://arxiv.org/abs/2608.08055) | Relações entre entidades, tempo, causa e trechos de origem. | Reavaliar se a bancada mostrar perdas ao ligar vários episódios. Quatro grafos ou uma etapa adicional de extração aumentariam a complexidade de escrita e de esquecimento. |
| [SimpleMem](https://arxiv.org/abs/2601.02553) | Condensar redundância e ajustar o contexto à pergunta. | Começar por compactação determinística no envio. Preservar o histórico original e o vínculo entre cada chamada e o resultado. |

Um [estudo pré-registrado de seleção de turnos](https://arxiv.org/abs/2609.34227) encontrou ganhos maiores de reordenação quando poucos trechos cabiam no contexto. Com mais espaço, a vantagem caiu e houve perdas na capacidade de se abster. O comparativo de extração ficou restrito ao LoCoMo. A receita de manter trechos originais e escolher bem o que mostrar merece ser a linha de base local.

## O que medir antes de ampliar

- **Autoria e tempo.** Depois de “treino às 7h”, “o Paulo treina às 6h” e “agora treino às 8h”, verificar separadamente meu horário atual, o anterior e o de Paulo. Repetir com mensagens em chats distintos e com uma sugestão nunca confirmada da agente.
- **Discrição.** Uma preferência só do privado, um pedido para não usar uma informação e uma pergunta sem evidência exigem respostas diferentes. O esquecimento explícito deve retirar também índices e procedimentos derivados.
- **Procedimentos.** Ensinar uma rotina, corrigi-la, recuperar a versão atual e tentar acessá-la como outra pessoa. Uma modificação concorrente não pode perder uma alteração já aceita.
- **Contexto.** Reproduzir conversas longas com rodadas de ferramentas. Medir a redução do prompt, a preservação da solicitação atual e a integridade dos pares de ferramenta. Verificar que nenhum corte no envio muda os originais em disco.
- **Custo e qualidade.** Comparar as mesmas conversas sintéticas em português, com e sem a mudança. Registrar separadamente evidência recuperada, resposta final, abstenção, vazamento entre pessoas, tokens, chamadas, latência e custo. O [LongMemEval](https://arxiv.org/abs/2410.10813) e o [LoCoMo-Conv](https://arxiv.org/abs/2609.03467) motivam testar também pedidos implícitos. Os estudos citados não estabelecem uma taxa de sucesso para esta instalação em português.

Esta pesquisa orienta experimentos. Não implica habilitar o piloto de memória, enviar conversas a novos provedores ou reescrever o núcleo da agente.

## Experimento na Supernova

O primeiro recorte do Mnemon usa a seleção de registros datados. O planejador, o Jev e a consolidação de linhas do tempo ficaram fora do experimento. A busca separa os trechos por conversa antes de ordená-los. A seleção experimental usa o decisor que a instalação já escolheu. Ela troca a pergunta de relevância de cada trecho por uma escolha entre as falas numeradas e a opção de se abster, na mesma requisição.

Com a memória habilitada, a chave `conversation.recall.temporal` controla esse experimento. O padrão é `false`. A escolha de uma fala exige maioria absoluta e uma distribuição válida sobre as opções oferecidas. Esse corte ainda precisa de calibração. Uma pergunta que exija várias falas do mesmo trecho pode perder evidência nessa modalidade. A busca continua considerando os chats da mesma pessoa. Manter cada trecho em um único chat evita diálogos fictícios, mas não constitui controle de divulgação entre chats.

Os [testes de recuperação](../../test/memory/recall_test.gleam) intercalam mensagens de dois chats e reproduzem o caso dos horários de treino. As probabilidades são simuladas. A bancada verifica a preservação das fontes, a seleção da fala indicada e a abstenção diante de resultados inválidos. Para medir a precisão semântica, falta comparar os dois modos com as mesmas perguntas inéditas em português e um provedor real autorizado.

## Como experimentar as rotinas

Em conversa privada com a agente, envie uma linha de cada vez.

```text
/habilidade ensinar entrega Conferir os testes e resumir os riscos.
/habilidade listar
/habilidade revisar entrega 1 Conferir os testes, revisar o diff e resumir os riscos.
/habilidade ver entrega
/habilidade ver entrega 1
```

A versão atual passa a ser a 2. Uma segunda tentativa de revisar a versão 1 será recusada. Para remover todas as revisões da biblioteca, use `/habilidade apagar entrega 2`. O comando `/esquecer confirmo` após `/esquecer` também apaga a biblioteca junto com as conversas. Apagar só uma habilidade preserva menções que a pessoa ou a agente já tenham feito nas mensagens comuns.

A biblioteca aceita 32 nomes de até 32 caracteres, 2.400 caracteres por revisão e até 1 MiB no total. Use letras sem acento, números, hífen ou sublinhado nos nomes. A criação e a revisão independem do serviço de memória vetorial. O modelo recebe os nomes e as versões em turnos privados e pode ler os passos da versão atual pela ferramenta `habilidade`. Instalações com lista explícita de ferramentas para membros precisam incluir esse nome em `capabilities.member.allowed`. A consulta depende do contexto de armazenamento publicado pelo runtime da agenda. As instruções são enviadas ao modelo quando consultadas, então evite segredos.
