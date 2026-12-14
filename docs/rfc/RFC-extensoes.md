# Extensões da Supernova — desenho técnico

**Proposta · 13/12/2026** · [PRD e critérios de aceite](../prd/PRD-extensoes.md) · [Componentes atuais](../architecture/COMPONENTS.md)

## Contrato comum

A identidade nasce no adaptador autenticado. O roteador resolve a pessoa, o papel, o canal de origem e a geração de esquecimento. A ferramenta recebe argumentos de negócio. Campos do pedido nunca escolhem principal, diretório privado, credencial ou destino de entrega.

1. Filtrar a oferta pelo papel, canal, serviço disponível e configuração. Revalidar no gateway a cada execução. Falhas de autorização, orçamento ou registro impedem a ação.
2. Para operações demoradas, registrar a intenção antes do efeito. A chave de deduplicação combina pessoa, canal, identificador estável da mensagem e operação. Uma repetição com argumentos diferentes retorna conflito. Persistir o identificador externo assim que disponível.
3. Separar produção e entrega. Estados propostos são `aguardando_aprovacao`, `reservada`, `em_execucao`, `produzida`, `entregue`, `falhou`, `cancelada` e `incerta`. Após queda entre envio e confirmação, consultar o serviço primeiro. Sem evidência suficiente, manter `incerta` e pedir revisão. Nunca repetir automaticamente uma cobrança ambígua.
4. Antes de publicar ou entregar, verificar dono, tentativa ativa e geração em `self/epoch`. Invalidar a tentativa ao cancelar. Não segurar trava de armazenamento durante rede ou inferência.
5. Manter regras e transições puras em `core`. Portas definem o contrato, adaptadores fazem I/O e a casca monta as dependências. Cada inferência usa `executor.run_with_context` com admissão no ledger. Não criar exceções de arquitetura.

Os nomes de ferramentas e estruturas abaixo são propostas de implementação. A implantação deve manter os leitores compatíveis com registros antigos e permitir desligar cada integração separadamente.

## E1

### Catálogo de habilidades

**E1-01.** Começar por um catálogo de pacotes declarativos mantido pelo operador. Um índice local aprovado fixa origem, identificador, versão e SHA-256 de cada arquivo. O manifesto contém descrição, instruções em texto, versão de esquema e permissões requeridas. Conferir o hash contra o índice confiável antes de interpretar o arquivo. Rejeitar caminhos absolutos, travessia, scripts, segredos embutidos identificáveis e formatos desconhecidos. O modelo não escolhe URLs de instalação. Distribuição pública e execução de plugins ficam fora do piloto.

**E1-02.** Estender `memory/skills` e o controle privado de `adapters/channel_common_router` com busca, prévia, instalação, atualização, reversão e remoção. Usar identificadores qualificados pela origem. A confirmação vincula pessoa, versão, hash e permissões exibidas. Se qualquer campo mudar, repetir a prévia. Salvar versões imutáveis e trocar a referência ativa atomicamente sob a trava privada já compartilhada com `/esquecer`. Preservar dados antigos como origem local. A leitura de instruções não amplia a lista de ferramentas.

**Teste e reversão.** Usar dois usuários, pacote alterado após a prévia e falha antes da troca de versão. Desativar a fonte impede novas instalações. A pessoa pode voltar à versão aprovada anterior.

## E2

### Mídia no chat

**E2-01.** Propor `gerar_imagem` e `gerar_video` como capacidades independentes de Canvas. Extrair o contrato de `scripts/console/media.py` para uma porta com operações de enviar, consultar, obter e cancelar. O primeiro adaptador atende ao ComfyUI configurado pelo operador. Aceitar apenas texto e parâmetros limitados de um fluxo previamente aprovado. Fixar a versão do fluxo na aprovação. Bloquear JSON arbitrário de nós, destinos de rede e caminhos fornecidos pelo modelo.

**E2-02.** Registrar o trabalho em `self/tasks`. Reservar cota de geração separada dos tokens do LLM, com limites de duração, tamanho e concorrência por pessoa. Um provedor tarifado exige teto explícito. Associar o ID remoto ao proprietário. Validar formato pelos bytes, tamanho e origem do arquivo antes de entregar pelo adaptador do canal. Nunca devolver caminhos locais como se fossem anexos. Se o backend oferecer apenas interrupção global, cancelar a entrega local sem interromper trabalhos de terceiros. Expirar temporários e integrar sua limpeza ao esquecimento.

**Teste e reversão.** Simular perda de confirmação, saída corrompida e cancelamento durante transferência. Homologar arquivos reais em ambiente isolado. Desligar novas submissões, reconciliar as já aceitas e manter consulta de estado até o encerramento.

## E3

### Projetos delegados

**E3-01.** Hoje `adapters/delegation.run` executa objetivos de chat. `core/project/actor` ainda chama `sub_agent.spawn` sem executor. Introduzir uma porta de execução por projeto, fornecida pela casca, com início e cancelamento por tentativa. Sem porta, manter o modo manual explicitamente identificado. No modo automático, recusar início sem contexto autorizado. O núcleo emite comandos e recebe eventos de conclusão sem importar o adaptador.

Cada nó recebe objetivo, referências somente aos resultados necessários e a interseção das capacidades do papel e do projeto. Começar com pesquisa e redação. Usar o trabalhador cancelável de `self/tasks`, sem abrir uma segunda árvore de processos. Aguardar fora da caixa de mensagens do orquestrador. Limitar concorrência pelo saldo de vagas da pessoa. Impedir delegação recursiva no piloto.

**E3-02.** Associar cada tentativa a pessoa, projeto, nó, geração e número crescente. Descartar eventos antigos. No modo automático, apenas sucesso integral libera dependentes. O tratamento atual de `ResultPartial` precisa mudar nesse modo. Antes de repetir, remover a tentativa antiga e registrar a nova. Após reinício, reconciliar com tarefas persistidas e exigir retomada explícita para pendências. O Kanban reflete o resultado apenas se o cartão ainda corresponder à revisão autorizada.

**Teste e reversão.** Executar grafo em diamante com barreiras explícitas. Inverter a ordem de conclusão, injetar evento repetido e negar orçamento entre rodadas. Ao desligar o modo automático, manter o quadro e a delegação avulsa.

## E4

### Protocolos externos

**E4-01.** Usar os casos de `scripts/console/test_bridge.py` como referência de compatibilidade. Isolar o transporte ACP por stdio e A2A por HTTP do adaptador `sim`. Ambos convertem texto em mensagens do roteador comum. Vincular o processo ACP a um perfil local provisionado. Mapear a credencial A2A a um único principal no servidor. Recusar diretórios, servidores MCP e identidades arbitrárias enviados por clientes. Manter A2A em loopback no piloto.

**E4-02.** Persistir o vínculo entre sessão externa, principal e conversa interna. Verificar esse vínculo em cada mensagem, consulta e cancelamento. Traduzir conclusão, falha e cancelamento para os estados suportados por cada protocolo. Publicar apenas capacidades testadas. Manter dados de diagnóstico fora do stdout ACP e segredos fora dos logs.

**Teste e reversão.** Reproduzir sessões com duas credenciais, IDs trocados, mensagens repetidas e desconexão. Desativar os transportes e revogar credenciais sem afetar os canais existentes.

## E5

### Canais e ferramentas

**E5-01.** Cruzar `channel/catalog`, os adaptadores iniciados em `casca/registry`, ferramentas registradas e permissões do papel. Expor na TUI a mesma lista efetiva do roteador. Diferenciar ausente, desabilitado, sem credencial, sem permissão e operacional. Para usuários comuns, ocultar detalhes de credenciais e políticas alheias.

#### O desenho

Uma função pura, `channel/capabilities`, recebe os **fatos** e devolve a matriz; quem monta os fatos é a casca, que é quem tem `config`, o catálogo e o registro de ferramentas. Assim o núcleo não aprende nome de canal (AGENTS.md, "Adding new channels") e o cálculo não abre socket, relógio nem arquivo.

```gleam
// O que o boot sabe de um canal, já em dado.
pub type ChannelFacts {
  ChannelFacts(
    name: String,
    support: ChannelSupport,      // o que o canal declarou em traits
    in_catalogue: Bool,           // o catálogo conhece o nome
    enabled: Bool,                // ligado na configuração
    missing_credentials: List(String),
  )
}

pub type Availability {
  Operational                       // em código, homologado e configurado
  Experimental                      // em código e configurado, sem homologação
  Disabled                          // em código e desligado
  MissingCredentials(fields: List(String))
  NotInCode                         // nome na configuração, sem adaptador
}

pub fn channel_matrix(facts: List(ChannelFacts)) -> List(ChannelEntry)
pub fn tool_matrix(names: List(String), role: RoleFacts) -> List(ToolEntry)
pub fn render(matrix: Matrix, role_label: String, is_admin: Bool) -> String
```

Três decisões que a matriz carrega:

- **A lista é a união**, não o catálogo: nome que aparece na configuração e não no catálogo sai como `NotInCode`. É o defeito que passa hoje em silêncio — canal ligado no `supernova.yaml` que nenhum adaptador atende.
- **O motivo é do mais grave para o mais brando:** `NotInCode` > `MissingCredentials` > `Disabled` > `Experimental` > `Operational`. Quem lê quer o primeiro impedimento, não a lista inteira.
- **Papel:** `tool_matrix` recebe `allowed` e `denied` do papel e devolve cada ferramenta com `Allowed`, `Denied` (negada explicitamente) ou `NotListed` (fora da lista). Para membro, o texto **não** mostra a lista do admin nem o valor de credencial nenhuma: mostra o nome do campo que falta, como `incomplete_channels` já faz no boot.

O que a matriz **não** precisa fazer: impedir a execução. O executor já recusa ferramenta fora da lista oferecida (`executor.is_declared_tool` → `Undeclared`), e a lista oferecida é a do papel (`closed_group.pure.tools_for`). A E5-01 publica o que já é verdade; se um dia a oferta deixar de ser a mesma lista, o teste da matriz não cobre isso e o do executor cobre.

A superfície é `/capacidades` (`ux.Command.Capabilities`), respondida pelo mesmo caminho de `/status`: a matriz sai do roteador, com o papel de quem perguntou. Sem canal iniciado, a resposta diz que o canal está desligado em vez de fingir suporte.

**E5-02.** Aplicar a suíte de contrato primeiro a Matrix. Escolher um canal adicional com base em demanda, autenticação verificável, IDs estáveis e suporte a chat privado. Implementar identidade, eventos, entrega e reconexão pelo contrato de canal já existente. Entregar texto primeiro e publicar mídia e interações só após homologação.

**Teste e reversão.** Gravar eventos sintéticos por canal, executar a mesma matriz de autorização e repetir após reconexão. Desabilitar o adaptador individualmente e drenar sua fila.

## E6

### Navegador e desktop

**E6-01.** No serviço `computador`, oferecer operações tipadas para listar e selecionar abas e responder a diálogos. Se necessário, manter CDP interno ao navegador isolado. Não oferecer uma porta de depuração nem comandos CDP livres ao modelo. Reusar as aprovações de navegação, envio e autenticação.

**E6-02.** Criar uma sessão gráfica efêmera por pessoa no ambiente isolado. A autorização identifica aplicativo, operações e expiração. Cada captura recebe uma revisão. Cliques exigem a revisão atual e coordenadas dentro da janela aprovada. Mudança de foco, revogação ou expiração invalida a autorização. Se o isolamento não estiver disponível, recusar a operação. Não encaminhar dispositivos de entrada, área de transferência ou tela do host.

**Teste e reversão.** Homologar com dois ambientes, uma janela de teste e troca de foco. Interromper durante uma sequência de ações. Confirmar descarte de quadros temporários. Desligar desktop independentemente do navegador.

## Verificação e implantação

Para cada história, começar por um teste que reproduza a lacuna. Usar relógio controlado, serviços falsos e sincronização explícita. Rodar os módulos afetados com `mise exec -- make test-only T="..."`. Antes da PR, verificar formatação, compilação com avisos tratados como erro, `make arquitetura`, `make coverage` e as suítes Python ou Node afetadas. Separar testes locais de pilotos com serviços reais.

Medir tentativas, recusas, repetições suprimidas, falhas, latência e entregas por integração. Evitar textos de pedidos, segredos e IDs pessoais como rótulos. Registrar em cada piloto quem executou, versão, precondições, resultado observável e procedimento de reversão. Vazamento entre pessoas ou cobrança duplicada suspende a integração afetada até correção e novo teste.
