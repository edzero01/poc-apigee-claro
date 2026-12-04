#!/usr/bin/env bash
# Configura un ambiente de Apigee X a partir de config/<env>/env.json:
#   - target server (crea o actualiza)
#   - KVM de ambiente, su entrada secreta y sus entradas de configuracion (kvm.entries)
#
# Uso:      bash scripts/config-env.sh <dev|qa|prod>
# Requiere: APIGEE_ORG, APIGEE_TOKEN, BACKEND_APIKEY; apigeecli y jq en el PATH.
# El valor de BACKEND_APIKEY NUNCA se imprime.
set -euo pipefail

ENV_NAME="${1:-}"
case "$ENV_NAME" in
  dev|qa|prod) ;;
  *) echo "Uso: $0 <dev|qa|prod>" >&2; exit 2 ;;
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
API="https://apigee.googleapis.com/v1/organizations/${APIGEE_ORG}/environments/${APIGEE_ENV}"
AUTH=(-H "Authorization: Bearer $APIGEE_TOKEN")

# Marca de propiedad: el pipeline SOLO modifica recursos que el mismo creo.
# La org es compartida; si un nombre ya existe y no tiene esta marca, se falla
# en lugar de sobrescribir configuracion ajena.
OWNER_MARK="managed-by:poc-api-cicd"

echo "==> [$APIGEE_ENV] Target server $TS_NAME -> $TS_HOST:$TS_PORT (TLS)"
if apigeecli targetservers create -n "$TS_NAME" -s "$TS_HOST" -p "$TS_PORT" --tls true -d "$OWNER_MARK" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null 2>&1; then
  echo "    creado"
else
  TS_DESC=$(curl -sf "${AUTH[@]}" "${API}/targetservers/${TS_NAME}" | jq -r '.description // empty') \
    || { echo "::error::No se pudo crear ni leer el target server $TS_NAME" >&2; exit 1; }
  if [ "$TS_DESC" != "$OWNER_MARK" ]; then
    echo "::error::El target server $TS_NAME ya existe y no lo administra este pipeline (description='$TS_DESC'). No se modifica." >&2
    exit 1
  fi
  echo "    ya existe (administrado por este pipeline); actualizando"
  apigeecli targetservers update -n "$TS_NAME" -s "$TS_HOST" -p "$TS_PORT" --tls true -d "$OWNER_MARK" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null
fi

echo "==> [$APIGEE_ENV] KVM $KVM_NAME"
if apigeecli kvms create -n "$KVM_NAME" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null 2>&1; then
  apigeecli kvms entries create -m "$KVM_NAME" -k managed-by -l "$OWNER_MARK" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null
  echo "    creado"
else
  KVM_OWNER=$(curl -sf "${AUTH[@]}" "${API}/keyvaluemaps/${KVM_NAME}/entries/managed-by" | jq -r '.value // empty' || true)
  if [ "$KVM_OWNER" != "$OWNER_MARK" ]; then
    echo "::error::El KVM $KVM_NAME ya existe y no lo administra este pipeline (sin entrada managed-by). No se modifica." >&2
    exit 1
  fi
  echo "    ya existe (administrado por este pipeline); se reutiliza"
fi

# Las respuestas de estos dos comandos contienen el valor del secreto:
# su salida (stdout y stderr) se descarta SIEMPRE.
echo "==> [$APIGEE_ENV] Entrada $KVM_KEY en $KVM_NAME (valor oculto)"
apigeecli kvms entries delete -m "$KVM_NAME" -k "$KVM_KEY" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null 2>&1 || true
if ! apigeecli kvms entries create -m "$KVM_NAME" -k "$KVM_KEY" -l "$BACKEND_APIKEY" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null 2>&1; then
  echo "No se pudo crear la entrada $KVM_KEY en el KVM $KVM_NAME" >&2
  exit 1
fi

# Entradas NO secretas (p. ej. quota-limit, que lee la politica KVM-GetQuotaConfig).
# Se reemplazan en cada ejecucion para que el KVM refleje siempre config/<env>/env.json.
while IFS=$'	' read -r KEY VALUE; do
  [ -n "$KEY" ] || continue
  if [ "$KEY" = "$KVM_KEY" ] || [ "$KEY" = "managed-by" ]; then
    echo "::error::La entrada $KEY de kvm.entries esta reservada" >&2; exit 1
  fi
  echo "==> [$APIGEE_ENV] Entrada $KEY=$VALUE en $KVM_NAME"
  apigeecli kvms entries delete -m "$KVM_NAME" -k "$KEY" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null 2>&1 || true
  if ! apigeecli kvms entries create -m "$KVM_NAME" -k "$KEY" -l "$VALUE" -e "$APIGEE_ENV" "${COMMON[@]}" >/dev/null 2>&1; then
    echo "No se pudo crear la entrada $KEY en el KVM $KVM_NAME" >&2
    exit 1
  fi
done < <(jq -r '.kvm.entries // {} | to_entries[] | [.key, .value] | @tsv' "$CONFIG")

echo "==> [$APIGEE_ENV] Configuracion de ambiente completa"
