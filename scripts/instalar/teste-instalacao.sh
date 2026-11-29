#!/bin/bash
# PRD-W, W-07: the installation without questions, on a clean machine,
# until /health/ready and the first admin's code. Fake keys, no key check,
# the agents' computer off; the Supernova image is built here, and Telegram
# is a fake on the container's loopback (scripts/instalar/teste/). The CI
# runs it (.github/workflows/instalar.yml); by hand, it needs Docker and
# leaves nothing behind.
set -euo pipefail

raiz="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
trabalho="$(mktemp -d)"
versao="0.0.0-teste"
registro="supernova-teste"

# shellcheck disable=SC2329  # called by the trap
limpa() {
  if [ -f "$trabalho/opt/docker-compose.yml" ]; then
    (cd "$trabalho/opt" && docker compose down -v --remove-orphans >/dev/null 2>&1) || true
  fi
  rm -rf "$trabalho"
}
trap limpa EXIT

docker build -t "$registro/supernova:$versao" "$raiz"
docker pull --quiet python:3.13-alpine >/dev/null

MONTAR_SEM_DIGEST=1 "$raiz/scripts/release/montar.sh" \
  "$versao" "$registro" "$trabalho/digests" "$trabalho/dist" teste/supernova

cat > "$trabalho/respostas.env" <<'RESPOSTAS'
INSTALAR_PROVEDOR=gemini
INSTALAR_CHAVE=chave-falsa
INSTALAR_TELEGRAM=123456:token-falso
INSTALAR_COMPUTADOR=nao
INSTALAR_CONFERIR=nao
INSTALAR_CONFIRMO=sim
RESPOSTAS

# The installation directory exists and is ours: no sudo here.
mkdir -p "$trabalho/opt"
export TELEGRAM_FALSO="$raiz/scripts/instalar/teste/telegram_falso.py"
export COMPOSE_FILE="docker-compose.yml:$raiz/scripts/instalar/teste/compose.teste.yml"
INSTALAR_DIR="$trabalho/opt" INSTALAR_PACOTE="$trabalho/dist" INSTALAR_SEM_PULL=1 \
  bash "$trabalho/dist/instalar.sh" --respostas "$trabalho/respostas.env" \
  | tee "$trabalho/saida.txt"

falha=0
confere() {
  if "$@"; then echo "ok   $*"; else echo "FALHA $*"; falha=1; fi
}
confere grep -q "A Supernova está no ar." "$trabalho/saida.txt"
confere grep -qE "SN-[A-Z2-9]{4}-[A-Z2-9]{4}" "$trabalho/saida.txt"
confere test "$(stat -c %a "$trabalho/opt/.env")" = 600
confere grep -q "mode: allowlist" "$trabalho/opt/supernova.yaml"
if grep -q "chave-falsa" "$trabalho/opt/supernova.yaml"; then
  echo "FALHA a chave foi parar no supernova.yaml"
  falha=1
fi
if [ "$falha" -ne 0 ]; then
  (cd "$trabalho/opt" && docker compose logs --tail 80 supernova) || true
fi
exit "$falha"
