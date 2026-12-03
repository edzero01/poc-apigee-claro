# poc-apigee-claro

PoC de CI/CD, DevSecOps y automatización para la migración **Apigee OPDK → Apigee X** de Claro CENAM.

El API proxy `poc-api` (basepath `/poc/v1`) y toda su configuración por ambiente viven como código en este repositorio. Un pipeline de GitHub Actions:

- valida el proxy y construye el bundle **una sola vez por commit**;
- lo despliega automáticamente en **DEV** y lo prueba invocándolo;
- promueve **la misma revisión de Apigee** (mismo bundle, mismo sha256) a **QA** tras una aprobación manual, y la etiqueta con un tag semántico;
- permite hacer **rollback** a demanda a la revisión N-1, o a una revisión indicada, con validación posterior.

```mermaid
flowchart LR
    A[commit / push<br/>a develop] --> B

    subgraph CI["CI (ci.yml)"]
        B[apigeelint<br/>xmllint<br/>JSON Schema<br/>gitleaks] --> C[build del bundle<br/>+ sha256<br/>artefacto 'bundle']
    end

    C --> D

    subgraph DEV["Deploy DEV (deploy-dev.yml)"]
        D[config env<br/>target server + KVM] --> E[import + deploy<br/>revision N] --> F[producto / app<br/>+ pytest] --> G[release.json<br/>+ comentario en commit]
    end

    G --> H{{"gate: aprobación<br/>environment qa"}}

    subgraph QA["Promote QA (promote-qa.yml)"]
        H --> I[verificar sha256<br/>y release.json] --> J[deploy de la MISMA<br/>revision N en qa] --> K[pytest] --> L[tag vX.Y.Z<br/>+ trazabilidad]
    end

    R([Rollback a demanda<br/>rollback.yml]) -. "N-1 o revisión indicada<br/>+ validación X-Revision" .-> DEV
    R -.-> QA
```

## Prerrequisitos

### Apigee X

- Organización de Apigee X con dos ambientes, **`dev`** y **`qa`**, cada uno en un **environment group distinto** y con su propio hostname:

  | Ambiente | Environment group | Hostname (ejemplo) |
  |---|---|---|
  | `dev` | `eval-group` | `https://<ip>.nip.io` |
  | `qa` | `qa-group` | `https://qa.<ip>.nip.io` |

- **Service account** de GCP con los roles `roles/apigee.admin` y `roles/apigee.deployer` sobre el proyecto de Apigee. Su llave JSON se guarda como secret de GitHub y nunca se versiona.
  - La acción `apigee-setup` documenta en comentarios cómo cambiar a **Workload Identity Federation**, que elimina la llave JSON.

### GitHub

**Environments:**

| Environment | Reglas de protección |
|---|---|
| `dev` | Ninguna (despliegue automático) |
| `qa` | *Required reviewers* (gate de aprobación) |

**Secrets y variables (nombres exactos):**

| Nombre | Tipo | Alcance | Uso |
|---|---|---|---|
| `GCP_SA_KEY` | Secret | Repositorio | Llave JSON del service account de Apigee |
| `APIGEE_ORG` | Variable | Repositorio | ID de la organización de Apigee X |
| `BACKEND_APIKEY` | Secret | Environment `dev` | Credencial del backend; se guarda en el KVM encriptado de `dev` |
| `BACKEND_APIKEY` | Secret | Environment `qa` | Credencial del backend; se guarda en el KVM encriptado de `qa` |
| `API_BASE_URL` | Variable | Environment `dev` | Hostname del environment group de `dev` |
| `API_BASE_URL` | Variable | Environment `qa` | Hostname del environment group de `qa` |
| `TAG_TOKEN` | Secret | Environment `qa` | PAT fine-grained, solo para este repo, con *Contents* y *Workflows*: *Read and write*. Solo publica el tag semántico (ver [Seguridad](#seguridad)). |

```powershell
gh variable set APIGEE_ORG --body "<org-id>"
Get-Content ruta\a\llave.json -Raw | gh secret set GCP_SA_KEY
gh secret   set BACKEND_APIKEY --env dev --body "<valor>"
gh secret   set BACKEND_APIKEY --env qa  --body "<valor>"
gh variable set API_BASE_URL --env dev --body "https://<host-dev>"
gh variable set API_BASE_URL --env qa  --body "https://<host-qa>"
gh secret   set TAG_TOKEN --env qa --body "<pat>"
```

### Herramientas

- **En el runner** (`ubuntu-latest`; todas se instalan solas en el workflow):
  - `apigeelint` (Node 24), `xmllint`, `check-jsonschema` y `gitleaks` (Docker);
  - `gcloud` (`google-github-actions/auth` y `setup-gcloud`), `apigeecli`, `jq`;
  - Python 3.12 con `pytest` y `requests`.
- **En local:**
  - Git y [GitHub CLI](https://cli.github.com/) (`gh`) para disparar y seguir el pipeline;
  - opcional: `apigeelint` y `xmllint` para validar antes de hacer push.

## Cómo ejecutar el pipeline

### 1. Deploy a DEV (automático)

Cada push a `develop` ejecuta CI y despliega en DEV:

```powershell
git push origin develop
gh run watch $(gh run list --workflow deploy-dev.yml --limit 1 --json databaseId --jq '.[0].databaseId')
```

También se puede lanzar manualmente: `gh workflow run deploy-dev.yml --ref develop`.

Los pull requests hacia `develop` y `main` ejecutan solo el CI (`ci.yml`): validación y build, sin despliegue.

### 2. Promoción a QA (manual, con aprobación)

Promueve la revisión de un Deploy DEV exitoso y crea el tag semántico sobre su commit:

```powershell
# dev_run_id: run de Deploy DEV a promover (vacío = el último exitoso en develop)
# version_tag: vX.Y.Z; debe ser nuevo
gh workflow run promote-qa.yml --ref develop -f dev_run_id=<run-id> -f version_tag=v1.2.0
```

El job `deploy qa` se detiene en el gate del environment `qa`. Se aprueba en el run → *Review deployments* → `qa` → *Approve and deploy*. Los run IDs de DEV se pueden listar con:

```powershell
gh run list --workflow deploy-dev.yml --branch develop --status success --limit 5
```

### 3. Rollback (a demanda)

```powershell
# N-1: la mayor revisión menor que la activa
gh workflow run rollback.yml --ref develop -f environment=qa

# A una revisión concreta (también sirve para volver hacia adelante: roll-forward)
gh workflow run rollback.yml --ref develop -f environment=dev -f revision=6
```

En `qa` el rollback también pasa por el gate de aprobación.

> **Nota:** las revisiones 1 a 3 de `poc-api` usan nombres de target server y KVM de otra PoC de la organización. No hagas rollback a ellas.

## Mapeo capacidad → implementación

Las 11 capacidades del documento de lineamientos de la PoC. **(C)** marca las capacidades críticas.

| # | Capacidad | Archivo(s) | Workflow / job / step |
|---|---|---|---|
| 1 (C) | Control de versiones del API proxy y sus configuraciones | `apiproxy/`, `config/<env>/env.json`, `.gitignore`, `.gitattributes`; ramas `main` y `develop`; tags `vX.Y.Z` | `promote-qa.yml` → `deploy qa` → *Tag semantico sobre el commit de origen* |
| 2 | Validación automática del artefacto antes del despliegue | `.github/workflows/ci.yml`, `schemas/env.schema.json` | `ci.yml` → `validar`: *apigeelint*, *xmllint*, *JSON Schema*, *gitleaks*, *Build del bundle*. Cualquier error corta el pipeline. |
| 3 (C) | Despliegue automatizado en DEV | `.github/workflows/deploy-dev.yml`, `.github/actions/apigee-setup/action.yml`, `scripts/config-env.sh` | `deploy-dev.yml` (push a `develop`) → `ci` → `deploy dev`: *Importar y desplegar el bundle* |
| 4 | Prueba de invocación del API desplegado | `tests/test_invoke.py`, `tests/requirements.txt`, `scripts/config-product.sh` | *Pruebas de invocacion* en `deploy dev`, `deploy qa` y `rollback`. Verifica 200, payload, headers y revisión, más un caso 401 sin API key. |
| 5 (C) | Promoción controlada del mismo artefacto DEV → QA | `.github/workflows/promote-qa.yml` | `preparar`: verifica sha256 y `release.json` del run de DEV. `deploy qa`: gate del environment `qa`; *Desplegar en QA la misma revision probada en DEV*, sin reempaquetar. |
| 6 | Parametrización diferenciada por ambiente | `config/dev/env.json`, `config/qa/env.json`, `apiproxy/targets/default.xml` (target server por nombre) | Variables y secrets por environment (`API_BASE_URL`, `BACKEND_APIKEY`). `scripts/config-env.sh`: target server y KVM de cada ambiente. |
| 7 | Gestión de proxy, policies, KVM, target server y API product | `apiproxy/` (6 policies: SpikeArrest, VerifyAPIKey, Quota, KVM, 2 AssignMessage), `scripts/config-env.sh`, `scripts/config-product.sh` | *Configurar ambiente (target server y KVM)*, *Importar y desplegar*, *Configurar producto, developer y app* |
| 8 (C) | Manejo seguro de credenciales | `.github/actions/apigee-setup/action.yml`, `scripts/*.sh`, `apiproxy/policies/KVM-GetBackendKey.xml`, `.gitignore` | GitHub Secrets por environment, KVM encriptado (`private.*`), `::add-mask::`, salidas descartadas, gitleaks en CI. Ver [Seguridad](#seguridad). |
| 9 | Trazabilidad commit → workflow → revisión | `apiproxy/policies/AM-SetResponse.xml` (`X-Build-SHA`, `X-Revision`), `release.json` | *Trazabilidad* en `deploy dev`, `deploy qa` y `rollback`: comentario en el commit con run, revisión y sha256; artefactos `release` y `release-qa`; deployments del environment; tag anotado con la revisión. |
| 10 (C) | Rollback a una revisión anterior y validación | `.github/workflows/rollback.yml` | `rollback`: *Calcular revision destino* (N-1), *Redesplegar revision destino*, *Pruebas de invocacion*, *Validar que responde la revision destino* (`X-Revision` y `X-Build-SHA`) |
| 11 | Entrega de logs y evidencias | `.github/workflows/*.yml` (steps *Publicar evidencias*) | Artefactos `evidencias-dev`, `evidencias-qa` y `evidencias-rollback-<env>` (JUnit XML, respuestas, JSON), con retención de 90 días. Resumen de cada run en `GITHUB_STEP_SUMMARY`. |

## Seguridad

Los secretos **nunca están en el código ni aparecen en los logs**. Lo garantizan varias capas:

1. **Nada sensible en el repositorio.**
   - La llave del service account y las credenciales del backend solo existen como GitHub Secrets.
   - `.gitignore` excluye `sa-*.json`, `*.key` y `.env`.
   - El CI ejecuta **gitleaks** en cada build y falla si detecta un secreto.
2. **Secrets acotados por environment.** `BACKEND_APIKEY` y `TAG_TOKEN` están definidos en el environment `dev` o `qa`. Un job solo los recibe si corre en ese environment, y en `qa` eso ocurre después de la aprobación.
3. **Enmascaramiento explícito.** GitHub ya oculta los valores de los secrets. Además, todo valor sensible que se *genera* durante el run se registra con `::add-mask::` antes de cualquier otra salida, así que si llegara a imprimirse aparecería como `***`:
   - el access token de GCP;
   - la API key de la app de Apigee;
   - el `TAG_TOKEN` y su header de autenticación.
4. **Salidas descartadas.** Los comandos de `apigeecli` cuya respuesta incluye un secreto envían stdout y stderr a `/dev/null`:
   - entradas del KVM;
   - creación de apps;
   - actualización de keys.
5. **Secreto cifrado en Apigee.**
   - La credencial del backend se guarda en un **KVM encriptado** de ambiente (`poc-api-config`).
   - El proxy la lee en una variable `private.*`, que Apigee no muestra en trace/debug.
   - El proxy elimina la API key del cliente antes de llamar al backend (`AM-SetBackendRequest`).
6. **Sin inyección en scripts.** Los inputs y outputs de los workflows se pasan a los scripts por `env:` y nunca se interpolan con `${{ }}` dentro de `run:`. Los inputs se validan con expresiones regulares (revisión numérica, `vX.Y.Z`).
7. **Mínimo privilegio en tokens.**
   - Los permisos del `GITHUB_TOKEN` se declaran por workflow y por job.
   - `TAG_TOKEN` es un PAT fine-grained, limitado a este repositorio, que se usa **solo** en el `git push` del tag. Hace falta porque el `GITHUB_TOKEN` no puede crear tags sobre commits que traen cambios en `.github/workflows/`. Antes de desplegar, un `git push --dry-run` verifica que tiene permiso de escritura.
8. **Aislamiento en una organización compartida.**
   - Los recursos propios (`poc-api-*`) llevan la marca `managed-by:poc-api-cicd`, en la descripción del target server y en una entrada del KVM.
   - Los scripts se niegan a modificar un recurso existente que no tenga esa marca.

## Estructura del repositorio

```
.
├── .github/
│   ├── actions/
│   │   └── apigee-setup/action.yml   # Autenticación GCP (token enmascarado) + apigeecli
│   └── workflows/
│       ├── ci.yml                    # Lint, validación, gitleaks y build único del bundle
│       ├── deploy-dev.yml            # CI + deploy automático a DEV + pruebas + trazabilidad
│       ├── promote-qa.yml            # Promoción de la misma revisión a QA con gate y tag
│       └── rollback.yml              # Rollback / roll-forward con validación
├── apiproxy/                         # API proxy poc-api (basepath /poc/v1)
│   ├── poc-api.xml
│   ├── policies/                     # SpikeArrest, VerifyAPIKey, Quota, KVM, AssignMessage x2
│   ├── proxies/default.xml
│   └── targets/default.xml           # LoadBalancer -> target server poc-api-backend
├── config/
│   ├── dev/env.json                  # Target server, KVM, product y app de DEV
│   └── qa/env.json                   # Ídem para QA
├── schemas/env.schema.json           # JSON Schema de config/<env>/env.json
├── scripts/
│   ├── config-env.sh                 # Target server + KVM encriptado (con marca de propiedad)
│   └── config-product.sh             # API product, developer, app y API key (enmascarada)
├── tests/
│   ├── requirements.txt
│   └── test_invoke.py                # Pruebas de invocación (pytest)
├── .gitattributes                    # LF en scripts/YAML/XML/JSON
└── .gitignore
```
