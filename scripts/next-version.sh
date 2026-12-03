#!/usr/bin/env bash
# Calcula la siguiente version semantica a partir de la ultima y del tipo de incremento.
#
# Uso:    bash scripts/next-version.sh <vX.Y.Z> <major|minor|patch>
# Salida: la nueva version (p. ej. v1.2.0) por stdout.
set -euo pipefail

LAST="${1:-}"
BUMP="${2:-}"

if ! [[ "$LAST" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "Version invalida: '$LAST' (formato vX.Y.Z)" >&2
  exit 1
fi
MAJOR=${BASH_REMATCH[1]}
MINOR=${BASH_REMATCH[2]}
PATCH=${BASH_REMATCH[3]}

case "$BUMP" in
  major) echo "v$((MAJOR + 1)).0.0" ;;
  minor) echo "v${MAJOR}.$((MINOR + 1)).0" ;;
  patch) echo "v${MAJOR}.${MINOR}.$((PATCH + 1))" ;;
  *) echo "Incremento invalido: '$BUMP' (major|minor|patch)" >&2; exit 1 ;;
esac
