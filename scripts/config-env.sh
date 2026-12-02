#!/usr/bin/env bash
# Configura un ambiente de Apigee X a partir de config/<env>/env.json:
#   - target server (crea o actualiza)
#   - KVM de ambiente y su entrada secreta
#
# Uso:      bash scripts/config-env.sh <dev|qa>
# Requiere: APIGEE_ORG, APIGEE_TOKEN, BACKEND_APIKEY; apigeecli y jq en el PATH.
# El valor de BACKEND_APIKEY NUNCA se imprime.
set -euo pipefail

ENV_NAME="${1:-}"
case "$ENV_NAME" in
  dev|qa) ;;
  *) echo "Uso: $0 <dev|qa>" >&2; exit 2 ;;
esac

: "${APIGEE_ORG:?Falta APIGEE_ORG}"
: "${APIGEE_TOKEN:?Falta APIGEE_TOKEN}"
: "${BACKEND_APIKEY:?Falta BACKEND_APIKEY}"

CONFIG="config/${ENV_NAME}/env.json"
[ -f "$CONFIG" ] || { echo "No existe $CONFIG" >&2; exit 1; }

APIGEE_ENV=$(jq -r '.environment'    "$CONFIG")
TS_NAME=$(jq -r '.targetServer.name' "$CONFIG")
TS_HOST=$(jq -r '.targetServer.host' "$CONFIG")
TS_PORT=$(jq -r '.targetServer.port' "$CONFIG")
KVM_NAME=$(jq -r '.kvm.name'         "$CONFIG")
KVM_KEY=$(jq -r '.kvm.secretKey'     "$CONFIG")

if [ "$APIGEE_ENV" != "$ENV_NAME" ]; then
  echo "El ambiente de $CONFIG ($APIGEE_ENV) no coincide con el argumento ($ENV_NAME)" >&2
  exit 1
fi

COMMON=(-o "$APIGEE_ORG" -t "$APIGEE_TOKEN" --disable-check --no-warnings)

echo "==> [$APIGEE_ENV] Target server $TS_NAME -> $TS_HOST:$TS_PORT (TLS)"
if ! apigeecli targetservers create -n "$TS_NAME" -s "$TS_HOST" -p "$TS_PORT" --tls true -e "$APIGEE_ENV" "${COMMON[@]}"; then
  echo "    ya existe; actualizando"
  apigeecli targetservers update -n "$TS_NAME" -s "$TS_HOST" -p "$TS_PORT" --tls true -e "$APIGEE_ENV" "${COMMON[@]}"
fi

echo "==> [$APIGEE_ENV] KVM $KVM_NAME"
apigeecli kvms create -n "$KVM_NAME" -e "$APIGEE_ENV" "${COMMON[@]}" \
  || echo "    el KVM ya existe; se reutiliza"

# Las respuestas de estos dos comandos contienen el valor del secreto:
# su salida (stdout y stderr) se descarta SIEMPRE.
echo "==> [$APIGEE_ENV] Entrada $KVM_KEY en $KVM_NAME (valor oculto)"
apigeecli kvms entries delete -m "$KVM_NAME" -k "$KVM_KEY" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null 2>&1 || true
if ! apigeecli kvms entries create -m "$KVM_NAME" -k "$KVM_KEY" -l "$BACKEND_APIKEY" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null 2>&1; then
  echo "No se pudo crear la entrada $KVM_KEY en el KVM $KVM_NAME" >&2
  exit 1
fi

echo "==> [$APIGEE_ENV] Configuracion de ambiente completa"
