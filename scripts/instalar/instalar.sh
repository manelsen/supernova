#!/bin/bash
# Instala a Supernova numa máquina Linux (PRD-W). Leia antes de rodar:
# docs/operations/INSTALAR.md.
#
#   bash instalar.sh            instala
#   bash instalar.sh detectar   só confere a máquina, sem mudar nada
#   bash instalar.sh preparar   confere e prepara o computador das agentes
#   bash instalar.sh codigo     um código novo para o primeiro admin
#   bash instalar.sh atualizar [versão]
#                               atualiza, com backup antes e volta se falhar
#   bash instalar.sh --respostas respostas.env
#                               instala sem perguntas (W-07); o modelo do
#                               arquivo está em docs/operations/INSTALAR.md
#
# O texto é simples, uma informação por linha, para ser lido por leitor de
# tela (W2). Nada roda com sudo sem mostrar o comando e pedir confirmação.
set -uo pipefail

# Onde o script lê a máquina. Os testes apontam para arquivos falsos.
OS_RELEASE="${INSTALAR_OS_RELEASE:-/etc/os-release}"
MEMINFO="${INSTALAR_MEMINFO:-/proc/meminfo}"
KVM="${INSTALAR_KVM:-/dev/kvm}"

# A versão que este instalador instala. scripts/release/montar.sh troca os
# marcadores pelos da versão publicada; as variáveis INSTALAR_* servem aos
# testes.
VERSAO="${INSTALAR_VERSAO-__VERSAO__}"
REPOSITORIO="${INSTALAR_REPOSITORIO-__REPOSITORIO__}"
IMAGEM="${INSTALAR_IMAGEM-__IMAGEM_SUPERNOVA__}"
DIR="${INSTALAR_DIR:-/opt/supernova}"
ESPERA="${INSTALAR_ESPERA:-180}"
# Sem perguntas: as respostas num arquivo KEY=valor. O Docker o lê para as
# perguntas (--env-file); aqui, só INSTALAR_SUDO e INSTALAR_COMPUTADOR.
RESPOSTAS="${INSTALAR_RESPOSTAS:-}"
# Só para o teste de instalação do CI (scripts/instalar/teste-instalacao.sh):
# a versão vem de uma pasta local, e as imagens já estão nesta máquina.
PACOTE="${INSTALAR_PACOTE:-}"
SEM_PULL="${INSTALAR_SEM_PULL:-}"

COMPOSE_MINIMO="2.33.1"
DOCKER_MINIMO="28.0.0"
DISCO_MINIMO_GB=10

# O que a detecção descobre, para os passos seguintes.
ARQUITETURA=""
VAGAS=0
RUNSC="falta"
FALTAS=0

diga() { printf '%s\n' "$*"; }
certo() { diga "Certo: $*"; }
aviso() {
  diga "Atenção: $1"
  shift
  for linha in "$@"; do diga "  $linha"; done
}
falta() {
  diga "Falta: $1"
  shift
  for linha in "$@"; do diga "  $linha"; done
  FALTAS=$((FALTAS + 1))
}

# Verdadeiro se a versão $1 é pelo menos $2 (números separados por ponto).
versao_ao_menos() {
  local IFS=.
  local -a a b
  read -r -a a <<< "${1%%[-+]*}"
  read -r -a b <<< "$2"
  local i
  for i in 0 1 2; do
    local x="${a[i]:-0}" y="${b[i]:-0}"
    x="${x//[^0-9]/}"
    y="${y//[^0-9]/}"
    x="${x:-0}"
    y="${y:-0}"
    if ((10#$x > 10#$y)); then return 0; fi
    if ((10#$x < 10#$y)); then return 1; fi
  done
  return 0
}

detectar_sistema() {
  local id="" id_like="" nome=""
  if [ -r "$OS_RELEASE" ]; then
    id="$(sed -n 's/^ID=//p' "$OS_RELEASE" | tr -d '"')"
    id_like="$(sed -n 's/^ID_LIKE=//p' "$OS_RELEASE" | tr -d '"')"
    nome="$(sed -n 's/^PRETTY_NAME=//p' "$OS_RELEASE" | tr -d '"')"
    [ -n "$nome" ] || nome="$(sed -n 's/^NAME=//p' "$OS_RELEASE" | tr -d '"')"
  fi
  case " $id $id_like " in
    *" debian "* | *" ubuntu "*)
      certo "sistema $nome."
      ;;
    *)
      falta "um sistema Debian ou Ubuntu. Esta máquina tem ${nome:-um sistema desconhecido}." \
        "Este instalador cobre Debian e Ubuntu: o gVisor e o firewall mudam de um" \
        "sistema para outro. Em outro sistema, siga o guia à mão:" \
        "docs/operations/INSTALAR.md, seção Outros sistemas."
      ;;
  esac
}

detectar_arquitetura() {
  local maquina
  maquina="$(uname -m)"
  case "$maquina" in
    x86_64 | amd64) ARQUITETURA=amd64 ;;
    aarch64 | arm64) ARQUITETURA=arm64 ;;
  esac
  if [ -n "$ARQUITETURA" ]; then
    certo "processador $ARQUITETURA."
  else
    falta "um processador amd64 ou arm64. Esta máquina é $maquina." \
      "As imagens da Supernova só existem para amd64 e arm64."
  fi
}

detectar_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    falta "o Docker." \
      "Instale o Docker Engine pelo guia oficial, para o seu sistema:" \
      "https://docs.docker.com/engine/install/" \
      "Depois, rode este instalador de novo."
    return
  fi
  local motor
  if ! motor="$(docker version --format '{{.Server.Version}}' 2>/dev/null)"; then
    falta "acesso ao Docker com o seu usuário." \
      "O Docker está instalado, mas não responde a você. Rode:" \
      "sudo usermod -aG docker \"\$USER\"" \
      "Saia da sessão, entre de novo e rode este instalador outra vez." \
      "Se ainda falhar, confira se o Docker está ligado: sudo systemctl start docker"
    return
  fi
  if versao_ao_menos "$motor" "$DOCKER_MINIMO"; then
    certo "Docker $motor."
  else
    falta "Docker 28 ou mais novo. Esta máquina tem o $motor." \
      "Atualize pelo guia oficial: https://docs.docker.com/engine/install/"
  fi

  local compose
  compose="$(docker compose version --short 2>/dev/null)"
  compose="${compose#v}"
  if [ -z "$compose" ]; then
    falta "o Docker Compose." \
      "Instale o pacote docker-compose-plugin pelo guia oficial do Docker."
  elif versao_ao_menos "$compose" "$COMPOSE_MINIMO"; then
    certo "Docker Compose $compose."
  else
    falta "Docker Compose $COMPOSE_MINIMO ou mais novo. Esta máquina tem o $compose." \
      "Atualize o pacote docker-compose-plugin."
  fi

  local runtimes
  runtimes="$(docker info --format '{{json .Runtimes}}' 2>/dev/null)"
  case "$runtimes" in
    *'"runsc"'*)
      RUNSC="registrado"
      certo "gVisor (runsc) registrado no Docker."
      ;;
    *)
      if command -v runsc >/dev/null 2>&1; then
        RUNSC="instalado"
        aviso "o gVisor (runsc) está instalado mas não registrado no Docker;" \
          "o próximo passo registra."
      else
        RUNSC="falta"
        aviso "o gVisor (runsc), que isola o computador das agentes, não está" \
          "instalado; o próximo passo instala."
      fi
      ;;
  esac

  local raiz livre_kb livre_gb
  raiz="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null)"
  livre_kb="$(df -Pk "${raiz:-/}" 2>/dev/null | awk 'NR == 2 { print $4 }')"
  livre_gb=$(( ${livre_kb:-0} / 1000000 ))
  if [ "$livre_gb" -ge "$DISCO_MINIMO_GB" ]; then
    certo "$livre_gb GB livres para o Docker."
  else
    falta "pelo menos $DISCO_MINIMO_GB GB livres para o Docker. Há $livre_gb GB em ${raiz:-/}." \
      "As imagens ocupam uns 5 GB, e cada pessoa guarda arquivos no computador dela." \
      "Libere espaço (por exemplo: docker system prune) e rode de novo."
  fi
}

detectar_kvm() {
  if [ -e "$KVM" ]; then
    certo "KVM disponível: o gVisor fica mais rápido."
  else
    aviso "sem KVM. O gVisor funciona sem ele, só um pouco mais devagar."
  fi
}

# Vagas do computador: min(4, (memória em GB - 1,5) / 1,5), PRD-W 3.1.
# Em décimos de GB, para fazer a conta com inteiros.
detectar_memoria() {
  local kb decimos
  kb="$(awk '/^MemTotal:/ { print $2 }' "$MEMINFO" 2>/dev/null)"
  kb="${kb:-0}"
  decimos=$(( kb / 100000 ))
  VAGAS=$(( (decimos - 15) / 15 ))
  [ "$VAGAS" -gt 4 ] && VAGAS=4
  [ "$VAGAS" -lt 0 ] && VAGAS=0
  local gb
  gb="$(( decimos / 10 )),$(( decimos % 10 ))"
  case "$VAGAS" in
    0)
      aviso "$gb GB de memória. O computador fica desligado: ele precisa de 3 GB ou mais." \
        "As agentes conversam normalmente, só não usam o computador."
      ;;
    1) certo "$gb GB de memória: o computador das agentes terá 1 vaga." ;;
    *) certo "$gb GB de memória: o computador das agentes terá $VAGAS vagas." ;;
  esac
  if [ "$VAGAS" -gt 0 ] && [ "$VAGAS" -lt 4 ]; then
    diga "  Cada vaga é um computador ligado ao mesmo tempo, com 1,5 GB."
    diga "  Com 8 GB seriam 4 vagas."
  fi
}

detectar_portas() {
  local ocupadas
  ocupadas="$(ss -Hltn 2>/dev/null | awk '{ n = split($4, p, ":"); print p[n] }')"
  local porta uso
  for porta in 3000 3001 9090; do
    case "$porta" in
      3000) uso="a tela de pareamento do WhatsApp" ;;
      3001) uso="o Grafana, painel de observabilidade" ;;
      9090) uso="o Prometheus, histórico das métricas" ;;
    esac
    if printf '%s\n' "$ocupadas" | grep -qx "$porta"; then
      aviso "a porta $porta já está em uso nesta máquina." \
        "Ela serve para $uso. Se for usar isso, libere a porta antes."
    fi
  done
}

detectar() {
  diga "Conferindo esta máquina. Nada é mudado nesta etapa."
  detectar_sistema
  detectar_arquitetura
  detectar_docker
  detectar_kvm
  detectar_memoria
  detectar_portas
  if [ "$FALTAS" -gt 0 ]; then
    diga "Faltam $FALTAS itens, descritos acima com o que fazer. Nada foi instalado."
    return 1
  fi
  diga "A máquina serve para a Supernova."
  return 0
}

# --------------------------------------------------------------------------
# Passos com sudo (W3): mostra os comandos, explica, pede confirmação, roda e
# confere. Sem gVisor funcionando e sem firewall, o computador fica desligado.

# O que os passos seguintes (o wizard, na imagem) recebem da máquina.
COMPUTADOR="ligado"
MOTIVO=""
export COMPUTADOR VAGAS

desliga_computador() {
  COMPUTADOR="desligado"
  MOTIVO="${1%.}"
  diga "O computador fica desligado: $1"
  diga "  As agentes conversam normalmente, só não usam o computador."
  diga "  Para ligá-lo depois, rode este instalador de novo."
}

# Uma resposta do arquivo de respostas, lida sem executar o arquivo.
resposta() {
  [ -n "$RESPOSTAS" ] || return 0
  sed -n "s/^$1=//p" "$RESPOSTAS" | tail -n 1 | tr -d "\"'"
}

# Pergunta sim ou não. Padrão: não. Sem resposta (fim da entrada), não.
# Sem perguntas, o sim para os passos com sudo é INSTALAR_SUDO=sim.
confirma() {
  if [ -n "$RESPOSTAS" ]; then
    if [ "$(resposta INSTALAR_SUDO)" = sim ]; then
      diga "$1 Sim, por INSTALAR_SUDO=sim nas respostas."
      return 0
    fi
    diga "$1 Não: sem INSTALAR_SUDO=sim nas respostas, nada roda com sudo."
    return 1
  fi
  local resposta=""
  diga "$1 Responda s para sim ou n para não. Padrão: n."
  read -r resposta || resposta=""
  case "$resposta" in
    s | S | sim | Sim | SIM) return 0 ;;
    *) return 1 ;;
  esac
}

# passo "título" "explicação"... -- comando... : cada comando é uma linha de
# shell, mostrada exatamente como roda.
passo() {
  local titulo="$1"
  shift
  diga ""
  diga "Passo: $titulo"
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    diga "$1"
    shift
  done
  shift
  diga "Os comandos, um por linha:"
  local comando
  for comando in "$@"; do diga "  $comando"; done
  if ! confirma "Rodar estes comandos agora?"; then
    diga "Nada foi rodado."
    return 1
  fi
  local numero=0
  for comando in "$@"; do
    numero=$((numero + 1))
    diga "Rodando o comando $numero de $#."
    if ! bash -c "$comando"; then
      diga "O comando $numero falhou:"
      diga "  $comando"
      return 1
    fi
  done
  return 0
}

GVISOR_CHAVE=/usr/share/keyrings/gvisor.gpg
GVISOR_FONTE="Types: deb
URIs: https://storage.googleapis.com/gvisor/releases
Suites: release
Components: main
Signed-By: $GVISOR_CHAVE"
export GVISOR_FONTE

instalar_gvisor() {
  if [ "$RUNSC" = "registrado" ]; then
    return 0
  fi
  local comandos=()
  if [ "$RUNSC" = "falta" ]; then
    comandos+=(
      "sudo apt-get update"
      "sudo apt-get install -y ca-certificates curl gnupg"
      "curl -fsSL -o gvisor.key https://gvisor.dev/archive.key"
      "sudo gpg --dearmor --yes -o $GVISOR_CHAVE gvisor.key"
      "rm gvisor.key"
      "printf '%s\\n' \"\$GVISOR_FONTE\" | sudo tee /etc/apt/sources.list.d/gvisor.sources >/dev/null"
      "sudo apt-get update"
      "sudo apt-get install -y runsc"
    )
  fi
  comandos+=("sudo runsc install" "sudo systemctl reload docker")
  if [ "$RUNSC" = "falta" ]; then
    diga ""
    diga "A fonte de pacotes do gVisor, que vai para /etc/apt/sources.list.d/gvisor.sources:"
    printf '%s\n' "$GVISOR_FONTE" | sed 's/^/  /'
  fi
  passo "instalar o gVisor" \
    "O gVisor isola o computador de cada pessoa do resto desta máquina." \
    "Os comandos vêm do guia oficial: https://gvisor.dev/docs/user_guide/install/" \
    -- "${comandos[@]}"
}

conferir_gvisor() {
  diga "Conferindo o gVisor: um contêiner de teste diz que sistema vê."
  local saida
  saida="$(docker run --rm --runtime=runsc alpine:3.22 dmesg 2>&1 | head -n 1)"
  case "$saida" in
    *gVisor*)
      certo "o gVisor funciona."
      return 0
      ;;
  esac
  diga "Atenção: o gVisor não funcionou. O contêiner de teste respondeu:"
  diga "  ${saida:-nada}"
  return 1
}

# O script de firewall que fica na máquina e roda a cada boot, depois do
# Docker: as regras de docs/operations/COMPUTADOR.md, sem repetir as que já
# existem.
# shellcheck disable=SC2016,SC2089
FIREWALL_SCRIPT='#!/bin/sh
# Supernova (PRD-W): os computadores das agentes não abrem conexões com esta
# máquina nem com redes privadas. Instalado por instalar.sh.
set -e
regra() { iptables -C "$@" 2>/dev/null || iptables -I "$@"; }
for ponte in brc+ br-computador; do
  regra INPUT -i "$ponte" -m conntrack --ctstate NEW -j DROP
  for rede in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16; do
    regra DOCKER-USER -i "$ponte" ! -o "$ponte" -d "$rede" \
      -m conntrack --ctstate NEW -j DROP
  done
done'

UNIDADE='[Unit]
Description=Supernova: firewall dos computadores das agentes
After=docker.service
Wants=docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/supernova-firewall
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target'
# shellcheck disable=SC2090
export FIREWALL_SCRIPT UNIDADE

FIREWALL_UNIDADE_ARQUIVO=/etc/systemd/system/supernova-firewall.service

# Verdadeiro se todas as regras já estão na máquina.
regras_presentes() {
  local ponte rede
  for ponte in brc+ br-computador; do
    sudo -n iptables -C INPUT -i "$ponte" -m conntrack --ctstate NEW -j DROP 2>/dev/null || return 1
    for rede in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16; do
      sudo -n iptables -C DOCKER-USER -i "$ponte" ! -o "$ponte" -d "$rede" \
        -m conntrack --ctstate NEW -j DROP 2>/dev/null || return 1
    done
  done
  return 0
}

instalar_firewall() {
  if regras_presentes; then
    certo "o firewall dos computadores já está nesta máquina."
    return 0
  fi
  diga ""
  diga "O script de firewall que vai para /usr/local/sbin/supernova-firewall:"
  printf '%s\n' "$FIREWALL_SCRIPT" | sed 's/^/  /'
  diga "E a unidade do systemd que o roda a cada boot, depois do Docker:"
  printf '%s\n' "$UNIDADE" | sed 's/^/  /'
  passo "firewall dos computadores" \
    "Sem estas regras, o computador de uma pessoa alcança os serviços desta máquina" \
    "e os da sua rede local." \
    -- \
    "printf '%s\\n' \"\$FIREWALL_SCRIPT\" | sudo tee /usr/local/sbin/supernova-firewall >/dev/null" \
    "sudo chmod 755 /usr/local/sbin/supernova-firewall" \
    "printf '%s\\n' \"\$UNIDADE\" | sudo tee $FIREWALL_UNIDADE_ARQUIVO >/dev/null" \
    "sudo systemctl daemon-reload" \
    "sudo systemctl enable --now supernova-firewall.service"
}

conferir_firewall() {
  diga "Conferindo o firewall."
  if ! regras_presentes; then
    diga "Atenção: as regras do firewall não estão na máquina."
    return 1
  fi
  certo "as regras do firewall estão na máquina."
  # Um computador de teste, numa ponte brc-, tenta abrir uma conexão com um
  # serviço desta máquina que escuta em todas as interfaces.
  local porta
  porta="$(ss -Hltn 2>/dev/null | awk '$4 ~ /^(0\.0\.0\.0|\*|\[::\]):/ { n = split($4, p, ":"); print p[n]; exit }')"
  if [ -z "$porta" ]; then
    diga "  Nenhum serviço desta máquina escuta em todas as interfaces;"
    diga "  a conferência fica pelas regras."
    return 0
  fi
  docker network create -o com.docker.network.bridge.name=brc-instalar supernova_instalar >/dev/null 2>&1
  local gateway alcancou=1
  gateway="$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' supernova_instalar 2>/dev/null)"
  if docker run --rm --runtime=runsc --network supernova_instalar bash:5.2 \
    timeout 3 bash -c "</dev/tcp/$gateway/$porta" >/dev/null 2>&1; then
    alcancou=0
  fi
  docker network rm supernova_instalar >/dev/null 2>&1
  if [ "$alcancou" -eq 0 ]; then
    diga "Atenção: um computador de teste ainda alcança esta máquina, na porta $porta."
    return 1
  fi
  certo "um computador de teste não alcança esta máquina (porta $porta)."
  return 0
}

preparar_computador() {
  if [ "$(resposta INSTALAR_COMPUTADOR)" = nao ]; then
    desliga_computador "as respostas pedem INSTALAR_COMPUTADOR=nao."
    return 0
  fi
  if [ "$VAGAS" -eq 0 ]; then
    desliga_computador "esta máquina tem menos de 3 GB de memória."
    return 0
  fi
  if ! instalar_gvisor; then
    desliga_computador "o gVisor não foi instalado."
    return 0
  fi
  if ! conferir_gvisor; then
    desliga_computador "o gVisor não funcionou. Veja docs/operations/COMPUTADOR.md."
    return 0
  fi
  if ! instalar_firewall; then
    desliga_computador "o firewall não foi instalado."
    return 0
  fi
  if ! conferir_firewall; then
    desliga_computador "o firewall não isolou o computador de teste."
    return 0
  fi
  certo "o computador das agentes está pronto, com $VAGAS vagas."
}

preparar() {
  detectar || return 1
  preparar_computador
}

# --------------------------------------------------------------------------
# A instalação (W-05): a pasta, a versão conferida, as perguntas dentro da
# imagem publicada e, só com um sim, a subida.

veio_de_uma_versao() {
  case "$VERSAO$REPOSITORIO$IMAGEM" in
    *__*) return 1 ;;
  esac
  [ -n "$VERSAO" ] && [ -n "$REPOSITORIO" ] && [ -n "$IMAGEM" ]
}

preparar_pasta() {
  if [ -d "$DIR" ] && [ -w "$DIR" ]; then
    return 0
  fi
  local dono
  dono="$(id -u):$(id -g)"
  passo "criar a pasta da instalação" \
    "A Supernova fica em $DIR, que passa a ser do seu usuário." \
    -- "sudo mkdir -p $DIR" "sudo chown $dono $DIR" || return 1
  if ! [ -d "$DIR" ] || ! [ -w "$DIR" ]; then
    diga "A pasta $DIR não ficou disponível para o seu usuário."
    return 1
  fi
}

# Uma versão, em versoes/<versão>/: o pacote, o instalar.sh e os sha256,
# conferidos. Fica guardada: é dela que se volta se uma atualização falhar.
baixar_pacote() {
  local versao="$1"
  local base="https://github.com/$REPOSITORIO/releases/download/v$versao"
  local pacote="supernova-$versao.tar.gz"
  local pasta="$DIR/versoes/$versao"
  if [ -r "$pasta/$pacote" ]; then
    return 0
  fi
  mkdir -p "$pasta"
  (
    cd "$pasta" || exit 1
    if [ -n "$PACOTE" ]; then
      cat "$PACOTE/$pacote" > "$pacote" || exit 1
      cat "$PACOTE/SHA256SUMS" > SHA256SUMS || exit 1
      cat "$PACOTE/instalar.sh" > instalar.sh || exit 1
    else
      curl -fsSL -o "$pacote" "$base/$pacote" || exit 1
      curl -fsSL -o SHA256SUMS "$base/SHA256SUMS" || exit 1
      curl -fsSL -o instalar.sh "$base/instalar.sh" || exit 1
    fi
    grep -q " $pacote\$" SHA256SUMS || exit 1
    sha256sum --ignore-missing -c SHA256SUMS >/dev/null || exit 1
  ) || {
    diga "Não consegui baixar ou conferir a versão $versao."
    diga "  Confira a internet desta máquina e tente de novo."
    return 1
  }
}

# Os arquivos da versão (o compose e o que ele monta) vão para a pasta da
# instalação; o supernova.yaml e o .env ficam como estão.
extrair() {
  local versao="$1"
  (cd "$DIR" && tar -xzf "versoes/$versao/supernova-$versao.tar.gz") || return 1
  if [ -r "$DIR/versoes/$versao/instalar.sh" ]; then
    cat "$DIR/versoes/$versao/instalar.sh" > "$DIR/instalar.sh"
  fi
  # /opt/supernova/supernova atualizar, e os outros comandos.
  # shellcheck disable=SC2016
  printf '%s\n' '#!/bin/bash' 'exec bash "$(dirname "$0")/instalar.sh" "$@"' \
    > "$DIR/supernova"
  chmod 755 "$DIR/supernova"
}

baixar() {
  diga ""
  diga "Baixando a versão $VERSAO e conferindo o sha256 dela."
  baixar_pacote "$VERSAO" || return 1
  extrair "$VERSAO" || {
    diga "Não consegui abrir o pacote da versão $VERSAO."
    return 1
  }
  certo "versão $VERSAO baixada e conferida."
  [ -n "$SEM_PULL" ] && return 0
  diga "Baixando a imagem da Supernova. Pode levar alguns minutos."
  if ! docker pull "$IMAGEM" >/dev/null; then
    diga "Não consegui baixar a imagem $IMAGEM."
    return 1
  fi
}

# As perguntas rodam dentro da imagem, como o seu usuário, e só enxergam a
# pasta da instalação. Saída 0: sim, arquivos gravados; 3: não; 1: falhou.
perguntas() {
  local extra=()
  if [ -n "$RESPOSTAS" ]; then
    extra=(--env-file "$RESPOSTAS" -e SUPERNOVA_INSTALAR_MODO=nao-interativo)
  elif [ -t 0 ]; then
    extra=(-t)
  fi
  docker run --rm -i "${extra[@]}" --user "$(id -u):$(id -g)" \
    -e HOME=/tmp \
    -e "SUPERNOVA_INSTALAR_COMPUTADOR=$COMPUTADOR" \
    -e "SUPERNOVA_INSTALAR_VAGAS=$VAGAS" \
    -e "SUPERNOVA_INSTALAR_MOTIVO=$MOTIVO" \
    -v "$DIR:/instalacao" \
    "$IMAGEM" \
    sh -c "exec erl -pa build/dev/erlang/*/ebin -noshell -eval 'supernova@@main:run(supernova@instalacao_main)'"
}

subir() {
  diga ""
  diga "Subindo a Supernova. Na primeira vez, as imagens levam alguns minutos."
  local puxa=(docker compose pull --quiet)
  local sobe=(docker compose up -d)
  if [ -n "$SEM_PULL" ]; then
    puxa=(true)
    sobe=(docker compose up -d --pull never)
  fi
  (cd "$DIR" && "${puxa[@]}" && "${sobe[@]}") || {
    diga "O Docker não conseguiu subir os serviços. Veja, na pasta $DIR:"
    diga "  docker compose ps"
    return 1
  }
  diga "Esperando a Supernova ficar pronta (até $ESPERA segundos)."
  local inicio=$SECONDS
  while [ $((SECONDS - inicio)) -lt "$ESPERA" ]; do
    if (cd "$DIR" && docker compose exec -T supernova \
      wget -qO- http://127.0.0.1:8080/health/ready >/dev/null 2>&1); then
      certo "a Supernova está pronta."
      diga "A Supernova está no ar."
      return 0
    fi
    sleep 2
  done
  diga "A Supernova não ficou pronta em $ESPERA segundos."
  diga "  Veja o que ela diz, na pasta $DIR:"
  diga "  docker compose logs supernova"
  return 1
}

# --------------------------------------------------------------------------
# Atualizar (W-08, W8): a versão nova, conferida; o backup dos dados e dos
# computadores; a subida; pronta, ou de volta à versão anterior com os
# dados de antes.

versao_instalada() {
  [ -r "$DIR/versao" ] && tr -d ' \n' < "$DIR/versao"
}

ultima_versao() {
  curl -fsSL "https://api.github.com/repos/$REPOSITORIO/releases/latest" \
    | sed -n 's/.*"tag_name": *"v\{0,1\}\([^"]*\)".*/\1/p' | head -n 1
}

# Os volumes da instalação: os do compose e os dos computadores das pessoas.
volumes() {
  local projeto
  projeto="$(basename "$DIR")"
  docker volume ls -q --filter "label=com.docker.compose.project=$projeto"
  docker volume ls -q --filter "label=supernova.despachante=1"
}

# Para tudo e guarda os volumes num .tar.zst em backups/; ficam os 3 últimos.
BACKUP=""
fazer_backup() {
  local antiga="$1"
  mkdir -p "$DIR/backups"
  BACKUP="backups/supernova-$antiga-$(date +%Y%m%d-%H%M%S).tar.zst"
  diga "Parando a Supernova e guardando os dados em:"
  diga "  $DIR/$BACKUP"
  (cd "$DIR" && docker compose stop) || return 1
  local ligados
  ligados="$(docker ps -q --filter label=supernova.despachante=1)"
  if [ -n "$ligados" ]; then
    # shellcheck disable=SC2086
    docker stop $ligados >/dev/null || return 1
  fi
  local vols=() v montagens=()
  mapfile -t vols < <(volumes)
  for v in "${vols[@]}"; do
    [ -n "$v" ] && montagens+=(-v "$v:/backup/$v:ro")
  done
  docker run --rm "${montagens[@]}" alpine:3.22 tar -C /backup -cf - . \
    | zstd -q -o "$DIR/$BACKUP" || return 1
  (
    cd "$DIR" || exit 0
    local guardados=(backups/supernova-*.tar.zst)
    [ -e "${guardados[0]}" ] || exit 0
    printf '%s\n' "${guardados[@]}" | sort | head -n -3 \
      | while read -r velho; do rm -f -- "$velho"; done
  )
  certo "dados guardados."
}

restaurar_backup() {
  local vols=() v montagens=()
  mapfile -t vols < <(volumes)
  for v in "${vols[@]}"; do
    [ -n "$v" ] && montagens+=(-v "$v:/backup/$v")
  done
  zstd -dc "$DIR/$BACKUP" | docker run --rm -i "${montagens[@]}" alpine:3.22 \
    sh -c 'for d in /backup/*; do find "$d" -mindepth 1 -delete; done; tar -C /backup -xf -'
}

atualizar() {
  local nova="${1:-}" antiga
  antiga="$(versao_instalada)"
  if [ -z "$antiga" ] || ! [ -r "$DIR/docker-compose.yml" ]; then
    diga "Não há instalação em $DIR para atualizar."
    diga "  Para instalar, rode: bash instalar.sh"
    return 1
  fi
  if [ -z "$nova" ]; then
    nova="$(ultima_versao)"
    if [ -z "$nova" ]; then
      diga "Não consegui saber qual é a última versão. Diga qual, por exemplo:"
      diga "  bash $DIR/instalar.sh atualizar 1.2.4"
      return 1
    fi
  fi
  if [ "$nova" = "$antiga" ]; then
    diga "A Supernova já está na versão $antiga."
    return 0
  fi
  diga "Atualizando a Supernova da versão $antiga para a $nova."
  baixar_pacote "$antiga" || return 1
  baixar_pacote "$nova" || return 1
  fazer_backup "$antiga" || {
    diga "Não consegui guardar os dados; nada mudou. Subindo a versão $antiga de novo."
    (cd "$DIR" && docker compose up -d) >/dev/null 2>&1
    return 1
  }
  extrair "$nova" || return 1
  if subir; then
    printf '%s\n' "$nova" > "$DIR/versao"
    diga "A Supernova está na versão $nova."
    return 0
  fi
  diga "A versão $nova não ficou pronta. Voltando à versão $antiga,"
  diga "  com os dados de antes da atualização."
  (cd "$DIR" && docker compose down) >/dev/null 2>&1
  extrair "$antiga" || return 1
  restaurar_backup || {
    diga "Não consegui restaurar os dados. O backup está em:"
    diga "  $DIR/$BACKUP"
    return 1
  }
  if subir; then
    printf '%s\n' "$antiga" > "$DIR/versao"
    diga "A Supernova voltou à versão $antiga, com os dados de antes."
  else
    diga "Nem a versão $antiga ficou pronta. O backup está em:"
    diga "  $DIR/$BACKUP"
  fi
  return 1
}

# O código de acesso do primeiro admin (W-06, W10): feito dentro do
# contêiner, que só quem tem o Docker desta máquina alcança. Depois do
# primeiro admin, códigos novos só por /acesso codigo, de um admin.
codigo() {
  local saida status=0
  saida="$(cd "$DIR" && docker compose exec -T supernova sh -c \
    "exec erl -pa build/dev/erlang/*/ebin -noshell -eval 'supernova@@main:run(supernova@primeiro_admin_main)'")" \
    || status=$?
  case "$status" in
    0)
      diga ""
      diga "O código de acesso do primeiro admin:"
      diga "  $saida"
      diga "Mande este código ao bot, numa conversa privada, em qualquer canal ligado."
      diga "Quem mandar primeiro vira admin. Ele vale 30 minutos e uma vez."
      diga "Se o prazo passar, gere outro com:"
      diga "  bash $DIR/instalar.sh codigo"
      return 0
      ;;
    2)
      diga "Esta instância já tem admin: não há código de primeiro admin."
      diga "  Para outra pessoa entrar, um admin manda ao bot: /acesso codigo"
      return 0
      ;;
    *)
      diga "Não consegui gerar o código de acesso."
      diga "  Veja o que a Supernova diz, na pasta $DIR:"
      diga "  docker compose logs supernova"
      return 1
      ;;
  esac
}

instalar() {
  if [ -n "$RESPOSTAS" ]; then
    case "$RESPOSTAS" in
      /*) ;;
      *) RESPOSTAS="$PWD/$RESPOSTAS" ;;
    esac
    if ! [ -r "$RESPOSTAS" ]; then
      diga "Não consegui ler o arquivo de respostas: $RESPOSTAS"
      return 1
    fi
    diga "Sem perguntas: as respostas vêm de $RESPOSTAS."
  fi
  if ! veio_de_uma_versao; then
    diga "Este instalador não veio da página de uma versão publicada."
    diga "  Baixe o instalar.sh da página da versão, no GitHub, e confira o sha256 dele."
    return 1
  fi
  preparar || return 1
  preparar_pasta || return 1
  baixar || return 1
  diga ""
  local codigo=0
  perguntas || codigo=$?
  case "$codigo" in
    0) subir && printf '%s\n' "$VERSAO" > "$DIR/versao" && codigo ;;
    3)
      diga "Nada subiu. Rode o instalador de novo quando quiser."
      return 0
      ;;
    *)
      diga "As perguntas não terminaram. Nada subiu."
      return 1
      ;;
  esac
}

principal() {
  local posicionais=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --respostas)
        RESPOSTAS="${2:-}"
        shift 2 || shift
        ;;
      *)
        posicionais+=("$1")
        shift
        ;;
    esac
  done
  set -- "${posicionais[@]}"
  case "${1:-instalar}" in
    detectar) detectar ;;
    preparar) preparar ;;
    instalar) instalar ;;
    codigo) codigo ;;
    atualizar) atualizar "${2:-}" ;;
    *)
      diga "Comando desconhecido: ${1:-}"
      diga "Use: bash instalar.sh, ou bash instalar.sh detectar"
      return 2
      ;;
  esac
}

principal "$@"
