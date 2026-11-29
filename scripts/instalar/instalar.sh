#!/bin/bash
# Instala a Supernova numa máquina Linux (PRD-W). Leia antes de rodar:
# docs/operations/INSTALAR.md.
#
#   bash instalar.sh            instala
#   bash instalar.sh detectar   só confere a máquina, sem mudar nada
#
# O texto é simples, uma informação por linha, para ser lido por leitor de
# tela (W2). Nada roda com sudo sem mostrar o comando e pedir confirmação.
set -uo pipefail

# Onde o script lê a máquina. Os testes apontam para arquivos falsos.
OS_RELEASE="${INSTALAR_OS_RELEASE:-/etc/os-release}"
MEMINFO="${INSTALAR_MEMINFO:-/proc/meminfo}"
KVM="${INSTALAR_KVM:-/dev/kvm}"

COMPOSE_MINIMO="2.33.1"
DOCKER_MINIMO="28.0.0"
DISCO_MINIMO_GB=10

# O que a detecção descobre, para os passos seguintes.
ARQUITETURA=""
VAGAS=0
RUNSC="falta"
TEM_KVM=0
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
    TEM_KVM=1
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

principal() {
  case "${1:-instalar}" in
    detectar) detectar ;;
    instalar) detectar ;;
    *)
      diga "Comando desconhecido: ${1:-}"
      diga "Use: bash instalar.sh, ou bash instalar.sh detectar"
      return 2
      ;;
  esac
}

principal "$@"
