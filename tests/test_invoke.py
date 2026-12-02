"""Pruebas de invocacion del proxy poc-api desplegado en Apigee X.

Variables de entorno:
  API_BASE_URL       (requerida) p. ej. https://dev.api.ejemplo.com
  API_KEY            (requerida) consumer key de la app del ambiente
  EXPECTED_ENV       (requerida) dev | qa
  EXPECTED_REVISION  (opcional)  revision desplegada en Apigee
  EXPECTED_SHA       (opcional)  SHA del commit inyectado en el bundle

Respuesta del proxy (policy AM-SetResponse):
  headers: X-Build-SHA, X-Revision, X-Environment
  payload: {"api", "version", "environment", "revision", "build", "backend"}
"""
import os
import time

import pytest
import requests

BASEPATH = "/poc/v1"
TIMEOUT = 30
# Una app recien creada puede tardar en propagarse: reintentos acotados ante 401,
# por debajo del SpikeArrest del proxy (30 por minuto).
RETRIES = 9
RETRY_WAIT = 10


def _env(name, required=True):
    value = os.environ.get(name, "").strip()
    if required and not value:
        pytest.fail(f"Falta la variable de entorno {name}")
    return value


@pytest.fixture(scope="module")
def url():
    return _env("API_BASE_URL").rstrip("/") + BASEPATH


def test_invocacion_con_api_key(url):
    api_key = _env("API_KEY")
    expected_env = _env("EXPECTED_ENV")
    expected_rev = _env("EXPECTED_REVISION", required=False)
    expected_sha = _env("EXPECTED_SHA", required=False)

    resp = None
    for intento in range(1, RETRIES + 1):
        resp = requests.get(url, headers={"x-api-key": api_key}, timeout=TIMEOUT)
        if resp.status_code != 401:
            break
        print(f"intento {intento}: 401 (la API key puede estar propagandose), reintentando...")
        time.sleep(RETRY_WAIT)

    assert resp.status_code == 200, f"HTTP {resp.status_code}: {resp.text[:500]}"

    body = resp.json()
    assert body.get("api") == "poc-api"
    assert body.get("environment") == expected_env
    assert body.get("version"), "falta 'version' en el payload"
    assert resp.headers.get("X-Environment") == expected_env

    if expected_rev:
        assert resp.headers.get("X-Revision") == expected_rev
        assert str(body.get("revision")) == expected_rev
    if expected_sha:
        assert resp.headers.get("X-Build-SHA") == expected_sha
        assert body.get("build") == expected_sha

    print(
        f"\nEVIDENCIA environment={body.get('environment')} version={body.get('version')} "
        f"revision={resp.headers.get('X-Revision')} build={resp.headers.get('X-Build-SHA')} "
        f"backend={body.get('backend')}"
    )


def test_invocacion_sin_api_key_da_401(url):
    resp = requests.get(url, timeout=TIMEOUT)
    assert resp.status_code == 401, f"HTTP {resp.status_code}: {resp.text[:500]}"
