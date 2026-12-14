# Extensões da Supernova

**Proposta para revisão · 13/12/2026** · [RFC](../rfc/RFC-extensoes.md) · [Roadmap](../PENDENCIAS.md#04-sem-data)

## Problema e resultado esperado

Na avaliação do Conselho de 13/12, funcionalidades encontradas em scripts, APIs internas e ferramentas de conversa receberam tratamentos diferentes. Uma pessoa deve conseguir descobrir o que sua agente pode fazer, entender o custo, autorizar uma ação e receber o resultado pelo canal de origem. O mantenedor precisa conseguir reproduzir cada afirmação de suporte.

A primeira entrega permite instalar uma habilidade revisada sem copiar instruções à mão. A segunda permite pedir uma imagem ou vídeo pelo chat. Depois vêm projetos delegados, interoperabilidade, canais e controle gráfico. Essa ordem vale dentro da proposta. A fila principal do projeto permanece intacta.

## Ponto de partida

- `/habilidade` mantém procedimentos privados versionados. Ainda falta um catálogo distribuível.
- [O console](../operations/CONSOLE.md) oferece texto via ACP/A2A e envio manual de fluxos ao ComfyUI. Canvas guarda blocos estruturados. A geração precisa chegar à conversa.
- [A delegação](../operations/DELEGACAO.md) roda objetivos no privado. O orquestrador de projetos ainda recebe resultados externos. [O Kanban](../operations/KANBAN.md) executa lotes de texto.
- [O computador](../operations/COMPUTADOR.md) já isola a pessoa e oferece navegador. Controle de aplicações gráficas exige permissões e testes próprios.

## Regras de entrega

Uma issue e uma PR por épico após aprovação. Cada história abaixo dá a mensagem do seu commit. Anexar à PR o teste que falhou antes da implementação, o resultado posterior e a evidência de aceite. Manter as opções novas desligadas até o piloto. Preservar dados existentes e testar duas pessoas com permissões diferentes. Nenhum pacote, canal ou agente externo concede permissões por conta própria.

### E1 — Catálogo de habilidades

[Desenho](../rfc/RFC-extensoes.md#e1) · Sem dependência nova

- **E1-01** `feat(skills): indexar catálogo e exibir origem e permissões`. Permitir buscar e inspecionar pacotes de uma fonte aprovada.
- **E1-02** `feat(skills): instalar e reverter versões por pessoa`. Mostrar diferenças e exigir confirmação da versão antes de instalar ou atualizar.

**Aceite**

- [ ] Ana inspeciona, instala, atualiza e reverte uma habilidade. Bruno não vê a cópia privada. Uma habilidade local homônima permanece intacta.
- [ ] Conteúdo adulterado, origem desconhecida ou permissão indisponível impedem a instalação. A versão anterior continua utilizável offline.
- [ ] Remover o pacote preserva procedimentos pessoais. `/esquecer` limpa cópias e histórico da pessoa.

### E2 — Imagem e vídeo na conversa

[Desenho](../rfc/RFC-extensoes.md#e2) · Reutiliza tarefas e aprovações

- **E2-01** `feat(media): gerar e entregar imagens pelo chat privado`. Apresentar pedido, destino e limite antes da execução.
- **E2-02** `feat(media): acompanhar e cancelar vídeos por pessoa`. Permitir consultar estado, cancelar e recuperar o resultado após reinício.

**Aceite**

- [ ] No piloto, a pessoa recebe uma imagem e um vídeo reproduzíveis no chat de origem. Registrar formato, duração da execução e consumo. Canvas não conta como geração.
- [ ] Recusa ou falta de cota produz zero submissões. Uma repetição da mensagem gera no máximo um trabalho.
- [ ] Uma saída inválida, cancelada ou de outra pessoa nunca é entregue. Canais sem suporte informam a limitação antes do envio ao gerador.

### E3 — Projetos com subagentes

[Desenho](../rfc/RFC-extensoes.md#e3) · Depende do executor autorizado de delegação

- **E3-01** `feat(project): executar objetivos do grafo com contexto autorizado`. Ligar o orquestrador ao executor e receber resultados automaticamente.
- **E3-02** `fix(project): propagar cancelamento e reconciliar tentativas`. Permitir interromper um projeto e retomar de forma explícita.

**Aceite**

- [ ] Duas pesquisas independentes correm em paralelo. Uma síntese só começa após os dois sucessos e recebe os dois resultados. O teste não injeta conclusão manual.
- [ ] Falta de orçamento, resposta vazia ou resultado parcial mantém o dependente bloqueado. Cada chamada aparece uma vez no registro de consumo.
- [ ] Cancelamento, reinício ou `/esquecer` impedem que uma resposta tardia reabra cartões, entregue dados ou dispare nova tentativa.

### E4 — ACP e A2A por identidade

[Desenho](../rfc/RFC-extensoes.md#e4) · Usa o ciclo de tarefas de E3 para trabalhos longos

- **E4-01** `feat(protocols): autenticar sessões ACP e A2A sem sim`. Conectar clientes ao roteador real com identidade vinculada pelo servidor.
- **E4-02** `feat(protocols): acompanhar e cancelar tarefas externas`. Publicar capacidades suportadas e erros de protocolo.

**Aceite**

- [ ] Um editor ACP e um cliente A2A completam dois turnos cada com `sim` desligado. O segundo turno preserva o contexto correto.
- [ ] Cliente sem credencial, sessão de outro membro e repetição do mesmo pedido não produzem chamadas extras. Cancelamento interrompe o trabalho vinculado.

### E5 — Canais e ferramentas verificáveis

[Desenho](../rfc/RFC-extensoes.md#e5) · Pode avançar com E4

- **E5-01** `feat(channels): publicar capacidades efetivas por canal e papel`. Mostrar recursos disponíveis e o motivo de indisponibilidade. A resposta sai em `/capacidades`, pelo mesmo caminho de `/status`, com o papel de quem perguntou.
- **E5-02** `feat(channels): homologar Matrix e integrar um novo canal`. Usar Matrix como referência existente. Selecionar o novo canal com o mantenedor conforme demanda e possibilidade de piloto.

**Aceite**

- [ ] A matriz distingue suporte em código, configuração local e piloto concluído. Uma ferramenta bloqueada não aparece como disponível nem executa por chamada direta.
- [ ] O motivo é o primeiro impedimento, não a lista, na ordem do RFC: sem adaptador vence falta de credencial, que vence desligado, que vence experimental. Credencial aparece pelo nome do campo, nunca pelo valor. O membro lê o canal em que está falando e as ferramentas do seu papel; a lista inteira de canais é do admin.
- [ ] Matrix e o canal escolhido passam por entrada, resposta, autorização privada, reconexão, duplicata e recusa em grupo. Registrar mídias e interações realmente suportadas.

### E6 — Navegador avançado e desktop isolado

[Desenho](../rfc/RFC-extensoes.md#e6) · Depende de aprovações privadas e do isolamento do computador

- **E6-01** `feat(browser): expor abas e diálogos por operações limitadas`. Permitir inspecionar abas e tratar um diálogo no navegador da pessoa.
- **E6-02** `feat(desktop): operar sessão gráfica temporária com revogação`. Pilotar captura, clique e digitação em um aplicativo de teste.

**Aceite**

- [ ] Em duas sessões simultâneas, cada pessoa vê e controla apenas sua própria janela. O piloto abre um editor, digita uma frase e confere o texto.
- [ ] Revogação, expiração e perda da sessão bloqueiam a próxima ação. Sem acesso à tela do host, porta de depuração pública ou captura persistente por padrão.

## Encerramento

Publicar em `docs/relatorios/` uma matriz com revisão Git, canal, papel, cenário, teste, evidência de piloto e limitações. Marcar separadamente o que só existe no console, o que a agente pode invocar e o que foi homologado. O percentual de semelhança com o Hermes não é critério de aceite. Em nova comparação, normalizar os pesos e manter a mesma régua entre rodadas.
