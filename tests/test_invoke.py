"""Pruebas de invocacion de la API de clientes (proxy poc-api) desplegada en Apigee X.

Variables de entorno:
  API_BASE_URL       (requerida) p. ej. https://dev.api.ejemplo.com
  API_KEY            (requerida) consumer key de la app del ambiente
  EXPECTED_ENV       (requerida) dev | qa | prod
  EXPECTED_REVISION  (opcional)  revision desplegada en Apigee
  EXPECTED_SHA       (opcional)  SHA del commit inyectado en el bundle

Contrato:
  GET  /customers        200 {"data": [...], "pagination": {...}, "meta": {...}}
  GET  /customers/{id}   200 {"data": {...}, "meta": {...}}
  POST /customers        201 {"data": {"id", "status", "attributes"}, "meta": {...}}
  errores                {"error": {"status", "code", "message", "correlationId"}}
  headers en toda respuesta: X-Build-SHA, X-Revision, X-Environment, x-correlation-id
"""
import json
import os
import pathlib
import re
import time

import pytest
import requests

BASEPATH = "/poc/v1"
TIMEOUT = 30
KEY_HEADER = "x-apikey"
# Una app recien creada puede tardar en propagarse: reintentos acotados ante 401,
# muy por debajo del SpikeArrest (10 por segundo) y de la cuota (100 por minuto en dev).
RETRIES = 9
RETRY_WAIT = 10
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
CONFIG_DIR = pathlib.Path(__file__).resolve().parent.parent / "config"


def _env(name, required=True):
    value = os.environ.get(name, "").strip()
    if required and not value:
        pytest.fail(f"Falta la variable de entorno {name}")
    return value


@pytest.fixture(scope="module")
def url():
    return _env("API_BASE_URL").rstrip("/") + BASEPATH


@pytest.fixture(scope="module")
def api_key():
    return _env("API_KEY")


@pytest.fixture(scope="module")
def expected_env():
    return _env("EXPECTED_ENV")


@pytest.fixture(scope="module")
def api(url, api_key):
    """Cliente con la API key; espera a que la key se propague (primer 401)."""
    session = requests.Session()
    session.headers[KEY_HEADER] = api_key
    for intento in range(1, RETRIES + 1):
        resp = session.get(f"{url}/customers", timeout=TIMEOUT)
        if resp.status_code != 401:
            break
        print(f"intento {intento}: 401 (la API key puede estar propagandose), reintentando...")
        time.sleep(RETRY_WAIT)

    def call(method, path, **kwargs):
        return session.request(method, url + path, timeout=TIMEOUT, **kwargs)

    return call


def _assert_trazabilidad(resp, expected_env):
    """Headers comunes de toda respuesta (exito o error)."""
    assert resp.headers.get("X-Environment") == expected_env
    assert UUID_RE.match(resp.headers.get("x-correlation-id", "")), resp.headers
    expected_rev = _env("EXPECTED_REVISION", required=False)
    expected_sha = _env("EXPECTED_SHA", required=False)
    if expected_rev:
        assert resp.headers.get("X-Revision") == expected_rev
    if expected_sha:
        assert resp.headers.get("X-Build-SHA") == expected_sha


def _assert_meta(body, resp, expected_env):
    meta = body.get("meta", {})
    assert meta.get("api") == "poc-api"
    assert meta.get("environment") == expected_env
    assert meta.get("version"), "falta meta.version"
    assert meta.get("correlationId") == resp.headers.get("x-correlation-id")
    assert str(meta.get("revision")) == resp.headers.get("X-Revision")
    assert meta.get("build") == resp.headers.get("X-Build-SHA")


def _assert_error(resp, status, code=None):
    assert resp.status_code == status, f"HTTP {resp.status_code}: {resp.text[:500]}"
    assert resp.headers.get("Content-Type", "").startswith("application/json")
    error = resp.json().get("error", {})
    assert error.get("status") == status
    assert error.get("code"), "falta error.code"
    assert error.get("message"), "falta error.message"
    assert error.get("correlationId") == resp.headers.get("x-correlation-id")
    if code:
        assert error.get("code") == code


# --- Operaciones -------------------------------------------------------------

def test_listar_clientes(api, expected_env):
    resp = api("GET", "/customers")
    assert resp.status_code == 200, f"HTTP {resp.status_code}: {resp.text[:500]}"
    body = resp.json()
    assert isinstance(body.get("data"), list) and body["data"], "data vacio"
    assert body.get("pagination") == {"page": 1, "size": 10, "returned": len(body["data"])}
    _assert_meta(body, resp, expected_env)
    _assert_trazabilidad(resp, expected_env)
    print(
        f"\nEVIDENCIA environment={body['meta']['environment']} revision={resp.headers.get('X-Revision')} "
        f"build={resp.headers.get('X-Build-SHA')} backend={body['meta'].get('backend')} "
        f"correlationId={resp.headers.get('x-correlation-id')}"
    )


def test_listar_clientes_paginado(api):
    resp = api("GET", "/customers", params={"page": 3, "size": 5})
    assert resp.status_code == 200, f"HTTP {resp.status_code}: {resp.text[:500]}"
    assert resp.json()["pagination"]["page"] == 3
    assert resp.json()["pagination"]["size"] == 5


def test_listar_clientes_paginacion_invalida(api, expected_env):
    resp = api("GET", "/customers", params={"size": 500})
    _assert_error(resp, 400, "INVALID_REQUEST")
    _assert_trazabilidad(resp, expected_env)


def test_obtener_cliente(api, expected_env):
    resp = api("GET", "/customers/CUS-0001")
    assert resp.status_code == 200, f"HTTP {resp.status_code}: {resp.text[:500]}"
    body = resp.json()
    assert body["data"]["id"] == "CUS-0001"
    _assert_meta(body, resp, expected_env)


def test_crear_cliente(api, expected_env):
    nuevo = {"name": "Cliente PoC", "email": "cliente.poc@example.com", "phone": "+50255550000"}
    resp = api("POST", "/customers", json=nuevo)
    assert resp.status_code == 201, f"HTTP {resp.status_code}: {resp.text[:500]}"
    body = resp.json()
    assert body["data"]["id"].startswith("CUS-")
    assert body["data"]["attributes"] == nuevo
    _assert_meta(body, resp, expected_env)


@pytest.mark.parametrize("payload", [
    {"name": "Sin email"},
    {"name": "Email invalido", "email": "no-es-email"},
    {"email": "sin.nombre@example.com"},
])
def test_crear_cliente_payload_invalido(api, payload):
    _assert_error(api("POST", "/customers", json=payload), 400, "INVALID_CUSTOMER")


def test_crear_cliente_json_mal_formado(api):
    resp = api("POST", "/customers", data='{"name": "x", "email": ',
               headers={"Content-Type": "application/json"})
    _assert_error(resp, 400, "INVALID_CUSTOMER")


def test_crear_cliente_payload_mayor_a_2kb(api):
    grande = json.dumps({"name": "x" * 2100, "email": "a@example.com"})
    resp = api("POST", "/customers", data=grande, headers={"Content-Type": "application/json"})
    _assert_error(resp, 413, "PAYLOAD_TOO_LARGE")


def test_crear_cliente_content_type_no_json(api):
    resp = api("POST", "/customers", data="name=x", headers={"Content-Type": "text/plain"})
    _assert_error(resp, 415, "UNSUPPORTED_MEDIA_TYPE")


# --- Politicas transversales ---------------------------------------------------

def test_quota_desde_kvm(api, expected_env):
    """El limite de Q-Quota viene del KVM: config/<env>/env.json -> kvm.entries.quota-limit."""
    config = json.loads((CONFIG_DIR / expected_env / "env.json").read_text(encoding="utf-8"))
    limite = config["kvm"]["entries"]["quota-limit"]
    resp = api("GET", "/customers")
    assert resp.status_code == 200, f"HTTP {resp.status_code}: {resp.text[:500]}"
    assert resp.headers.get("X-RateLimit-Limit") == limite
    assert int(resp.headers.get("X-RateLimit-Remaining", "-1")) >= 0


def test_ruta_inexistente_da_404(api, expected_env):
    resp = api("GET", "/orders")
    _assert_error(resp, 404, "NOT_FOUND")
    _assert_trazabilidad(resp, expected_env)


def test_metodo_no_soportado_da_404(api):
    _assert_error(api("DELETE", "/customers/CUS-0001"), 404, "NOT_FOUND")


def test_sin_api_key_da_401(url, expected_env):
    resp = requests.get(f"{url}/customers", timeout=TIMEOUT)
    _assert_error(resp, 401)
    _assert_trazabilidad(resp, expected_env)


def test_api_key_invalida_da_401(url):
    resp = requests.get(f"{url}/customers", headers={KEY_HEADER: "key-invalida"}, timeout=TIMEOUT)
    _assert_error(resp, 401)
