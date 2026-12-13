# Rotinas que a pessoa ensina

Uma habilidade é um procedimento que a pessoa escreve, versionado, guardado na pasta dela. Serve para o que se repete: o formato de um relatório, o passo a passo de um fechamento, o jeito de pedir um orçamento.

Ensinar não dá poder nenhum à agente: os passos são **dados**. Quem lê um procedimento continua precisando da permissão de cada ferramenta que ele menciona. A frase está no retorno da ferramenta, não no prompt, para não depender de o modelo lembrar.

## Comandos

Tudo no privado, respondido pelo código, sem chamar o modelo.

```text
/habilidade listar
/habilidade ensinar fechamento 1. conferir as notas 2. somar por centro de custo 3. mandar o resumo
/habilidade ver fechamento
/habilidade revisar fechamento 1 1. conferir as notas 2. somar por centro de custo 3. mandar o resumo e o total
/habilidade apagar fechamento 2
```

- `listar` mostra `nome vN` de cada habilidade, em ordem alfabética. Sem nada ensinado, a resposta é a instrução de uso.
- `ensinar <nome> <passos>` cria a versão 1. Tudo depois do nome são os passos, até 2.400 caracteres. Ensinar um nome que já existe **não** sobrescreve: a resposta aponta a versão atual e o caminho é `revisar`.
- `ver <nome>` mostra os passos da versão atual; `ver <nome> <versão>` mostra aquela versão.
- `revisar <nome> <versão> <passos>` cria a próxima versão e **exige a versão atual**: se a biblioteca mudou no meio do caminho, a resposta diz qual é a versão vigente e nada é gravado.
- `apagar <nome> <versão>` também exige a versão atual, para não apagar o que não se leu.

O nome é uma palavra: até 32 bytes, só `a-z`, `0-9`, `_` e `-`. Não há aspas nem espaço no nome — o resto da linha são os passos.

## O que a agente vê

A ferramenta `habilidade` só aparece em turno privado iniciado pela pessoa. A descrição traz os **nomes** das habilidades; os passos não vão para o prompt. Quando o assunto aparece, a agente lê uma habilidade com `{"nome":"fechamento"}`, e recebe os passos da versão atual — ou a recusa, com a versão vigente, se ela pedir uma versão vencida.

Ler uma habilidade não entra no registro pesquisável da conversa: o procedimento é da pessoa e não precisa voltar como resultado de busca.

## Limites e armazenamento

- Até 32 habilidades por pessoa e 1 MiB de arquivo. Ao passar do limite, a resposta pede que se apague uma antes de continuar; nada é gravado pela metade.
- O arquivo é `conversations/habilidades.json`, na pasta da pessoa, escrito de forma atômica sob a mesma trava do quadro e do esquecimento. Se o arquivo estiver ilegível, a operação é recusada em vez de sobrescrever o que existe.
- **`/esquecer` apaga as habilidades junto com os demais dados da pessoa.**

## Quando a pessoa não está no privado

Em grupo, a ferramenta não é oferecida e o comando responde que é para usar no privado. Uma mensagem sintética — resposta de tarefa, por exemplo — não abre a biblioteca.
