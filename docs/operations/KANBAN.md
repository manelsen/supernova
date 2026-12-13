# Quadro pessoal da Supernova

Em uma conversa privada, envie `/kanban` para ver o quadro ou `/kanban ajuda` para consultar os comandos. Os comandos funcionam localmente, sem chamar o modelo. O quadro pertence à pessoa e é compartilhado entre suas conversas privadas.

## Exemplo com o quadro vazio

```text
/kanban criar Revisar o relatório
/kanban criar Publicar a revisão
/kanban depender 2 1
/kanban proxima
/kanban assumir
/kanban comentar 1 Conferi os números
/kanban concluir 1
/kanban ver 2
```

O cartão 2 fica bloqueado até a conclusão do cartão 1. `proxima` mostra o cartão disponível mais antigo. `assumir` seleciona o primeiro disponível no momento do comando e o move para “em andamento” numa única operação. O quadro registra o progresso. Nenhuma dessas ações executa o trabalho descrito no cartão.

## Operações e limites

- Use `iniciar N`, `pausar N`, `concluir N` ou `reabrir N` para mudar o estado. As dependências não podem formar ciclos nem bloquear retroativamente uma tarefa já iniciada. Use `liberar N M` para remover a dependência de N em relação a M enquanto N estiver por fazer.
- Use `renomear N título` e `comentar N texto`. O título aceita até 160 caracteres em uma linha e o comentário até 240. O comando inteiro, sem o prefixo, aceita até 1.024 bytes. `ver N` mostra as dependências e as dez ações mais recentes com autor e horário UTC. Comentários antigos saem desse histórico.
- `arquivar N` torna um cartão concluído somente leitura. Ele continua contando para o limite de 500 cartões por pessoa e satisfazendo dependências. Consulte as páginas de dez cartões com `listar` ou `arquivados`. Para pular os primeiros dez, use `listar 10` ou `arquivados 10`.
- O arquivo `conversations/kanban.json` fica na pasta da pessoa. Se o arquivo estiver ilegível, a Supernova recusa a operação para preservar os dados. **/esquecer apaga o quadro junto com os demais dados da pessoa.**

## Acesso pelo modelo

A ferramenta `kanban` aceita um argumento como `{"comando":"ver 2"}`. Ela pode ler e alterar cartões em turnos privados iniciados pela pessoa. Grupos e tarefas em segundo plano ficam de fora. Em instalações com lista explícita de ferramentas, inclua `kanban` em `capabilities.member.allowed` para permitir esse acesso aos membros.

## Executar um lote de textos

Em uma conversa privada, a pessoa pode autorizar o dispatcher com um comando separado. Exemplo para um quadro vazio:

```text
/kanban criar Escreva um convite de duas frases para a feira de livros
/kanban criar Traduza o convite anterior para inglês
/kanban depender 2 1
/kanban executar 1 2
```

O comando aceita de um a cinco números distintos de cartões por fazer. Inclua os pré-requisitos pendentes no mesmo lote. O dispatcher escolhe primeiro o cartão disponível mais antigo. Cada passo recebe o título e os textos anteriores desse lote. Comentários, resultados de outros lotes e histórico do chat ficam de fora.

O papel precisa de `kanban` e `tarefa`. A execução usa o modelo da conversa, com admissão e cobrança pelo kernel. Cada cartão tem uma rodada sem ferramentas. O modelo deve indicar que produziu o texto com o prefixo `FEITO `. O dispatcher conserva até 650 caracteres por resposta e envia o resultado pelo mecanismo de tarefas. Revise o conteúdo antes de usá-lo.

Se o modelo não concluir um cartão, o dispatcher o devolve à fila e interrompe o lote. Se o quadro mudar durante a execução, o lote para para preservar a alteração. Uma interrupção abrupta, um cancelamento ou uma alteração concorrente podem deixar um cartão em andamento. Confira com `/kanban ver N` e use `/kanban pausar N` para devolvê-lo à fila. O dispatcher nunca retoma automaticamente um lote interrompido.
