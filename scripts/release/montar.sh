#!/bin/bash
# Assembles what a release page carries (PRD-W, W-01): the compose that
# points at the published images by version and digest, the files it
# mounts, and their SHA-256 sums. Run by .github/workflows/release.yml after
# the images are built; needs yq (mikefarah, v4), which the GitHub runner has.
#
#   scripts/release/montar.sh <versão> <registro> <pasta dos digests> <saída> <repositório>
#
# <pasta dos digests> holds one file per image, named after it
# (supernova, supernova-computador, supernova-despachante, supernova-saida),
# each with the image's digest (sha256:...).
set -euo pipefail

if [ "$#" -ne 5 ]; then
  echo "uso: $0 <versão> <registro> <pasta dos digests> <saída> <repositório>" >&2
  exit 2
fi

versao="$1"
registro="$2"
digests="$3"
saida="$4"
repositorio="$5"
raiz="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# The services Supernova builds, and the image each becomes.
servicos=(supernova computador despachante saida)
imagem_de() {
  case "$1" in
    supernova) echo supernova ;;
    *) echo "supernova-$1" ;;
  esac
}

referencia() {
  local imagem digest
  imagem="$(imagem_de "$1")"
  # Only for the CI's installation test: images built on the runner, which
  # have no registry digest.
  if [ -n "${MONTAR_SEM_DIGEST:-}" ]; then
    echo "$registro/$imagem:$versao"
    return
  fi
  digest="$(tr -d ' \n' < "$digests/$imagem")"
  case "$digest" in
    sha256:*) ;;
    *) echo "digest inválido para $imagem: '$digest'" >&2; exit 1 ;;
  esac
  echo "$registro/$imagem:$versao@$digest"
}

rm -rf "$saida"
mkdir -p "$saida/pacote"

compose="$saida/pacote/docker-compose.yml"
cp "$raiz/docker-compose.yml" "$compose"
for servico in "${servicos[@]}"; do
  ref="$(referencia "$servico")"
  REF="$ref" yq -i ".services.$servico.image = strenv(REF) | del(.services.$servico.build)" "$compose"
done
REF="$(referencia computador)" yq -i '.services.despachante.environment.DESPACHANTE_IMAGEM = strenv(REF)' "$compose"
# A release's computer image comes from the registry, by digest: the
# dispatcher does not build it, and the package carries no build context.
yq -i 'del(.services.despachante.environment.DESPACHANTE_CONTEXTO) | del(.services.despachante.volumes[] | select(. == "./computador:/contexto/computador:ro"))' "$compose"
if yq -e '.services.despachante.volumes[] | select(test("contexto"))' "$compose" >/dev/null 2>&1; then
  echo "o compose de release ainda monta o contexto do computador" >&2
  exit 1
fi

# Nothing may still be built on the host (W4).
if yq -e '.services[] | select(has("build"))' "$compose" >/dev/null 2>&1; then
  echo "o compose de release ainda constrói algum serviço" >&2
  exit 1
fi

# The files the compose mounts.
for arquivo in computador/resolv.conf searxng/settings.yml cloudflared/config.yml monitoring; do
  mkdir -p "$saida/pacote/$(dirname "$arquivo")"
  cp -R "$raiz/$arquivo" "$saida/pacote/$arquivo"
done

tar -C "$saida/pacote" -czf "$saida/supernova-$versao.tar.gz" .
cp "$compose" "$saida/docker-compose.yml"
# The installer installs this version: its markers become the release's.
sed -e "s|__VERSAO__|$versao|" \
  -e "s|__REPOSITORIO__|$repositorio|" \
  -e "s|__IMAGEM_SUPERNOVA__|$(referencia supernova)|" \
  "$raiz/scripts/instalar/instalar.sh" > "$saida/instalar.sh"
if grep -q '__[A-Z_]*__' "$saida/instalar.sh"; then
  echo "o instalar.sh ainda tem marcadores" >&2
  exit 1
fi
rm -rf "$saida/pacote"

(cd "$saida" && sha256sum -- * > SHA256SUMS)
echo "pronto em $saida:"
cat "$saida/SHA256SUMS"
