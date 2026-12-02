#!/usr/bin/env bash
# Crea (si no existen) el API product, el developer y la app de config/<env>/env.json,
# obtiene la API key de la app y la exporta enmascarada a GITHUB_ENV como API_KEY.
#
# Uso:      bash scripts/config-product.sh <dev|qa>
# Requiere: APIGEE_ORG, APIGEE_TOKEN; apigeecli, jq y curl en el PATH.
set -euo pipefail

ENV_NAME="${1:-}"
case "$ENV_NAME" in
  dev|qa) ;;
  *) echo "Uso: $0 <dev|qa>" >&2; exit 2 ;;
esac

: "${APIGEE_ORG:?Falta APIGEE_ORG}"
: "${APIGEE_TOKEN:?Falta APIGEE_TOKEN}"

PROXY_NAME="poc-api"
CONFIG="config/${ENV_NAME}/env.json"
[ -f "$CONFIG" ] || { echo "No existe $CONFIG" >&2; exit 1; }

APIGEE_ENV=$(jq -r '.environment'              "$CONFIG")
PRODUCT=$(jq -r '.product.name'                "$CONFIG")
PRODUCT_DISPLAY=$(jq -r '.product.displayName' "$CONFIG")
APP=$(jq -r '.app.name'                        "$CONFIG")
EMAIL=$(jq -r '.app.developer'                 "$CONFIG")
DEV_USER="${EMAIL%@*}"

COMMON=(-o "$APIGEE_ORG" -t "$APIGEE_TOKEN" --disable-check --no-warnings)

# La respuesta de apps create trae la consumer key: la salida de los tres se descarta.
echo "==> [$APIGEE_ENV] API product $PRODUCT (proxy $PROXY_NAME)"
apigeecli products create -n "$PRODUCT" -m "$PRODUCT_DISPLAY" -e "$APIGEE_ENV" -p "$PROXY_NAME" -f auto "${COMMON[@]}" >/dev/null 2>&1 \
  || echo "    ya existe; se reutiliza"

echo "==> Developer $EMAIL"
apigeecli developers create -n "$EMAIL" -f PoC -s Claro -u "$DEV_USER" "${COMMON[@]}" >/dev/null 2>&1 \
  || echo "    ya existe; se reutiliza"

echo "==> App $APP"
apigeecli apps create -n "$APP" -e "$EMAIL" -p "$PRODUCT" "${COMMON[@]}" >/dev/null 2>&1 \
  || echo "    ya existe; se reutiliza"

# Si algo de lo anterior fallo por otra causa (permisos, token), este curl falla y corta el script.
API_KEY=$(curl -sf -H "Authorization: Bearer $APIGEE_TOKEN" \
  "https://apigee.googleapis.com/v1/organizations/${APIGEE_ORG}/developers/${EMAIL}/apps/${APP}" \
  | jq -r '.credentials[0].consumerKey')

# Enmascarar ANTES de cualquier otra salida.
echo "::add-mask::${API_KEY}"

if [ -z "$API_KEY" ] || [ "$API_KEY" = "null" ]; then
  echo "No se pudo obtener la API key de la app $APP" >&2
  exit 1
fi

if [ -n "${GITHUB_ENV:-}" ]; then
  echo "API_KEY=${API_KEY}" >> "$GITHUB_ENV"
  echo "==> API key de $APP exportada a GITHUB_ENV como API_KEY (enmascarada)"
else
  echo "==> GITHUB_ENV no definido (ejecucion local): API_KEY no se exporta" >&2
fi
