# poc-apigee-claro

PoC de CI/CD, DevSecOps y automatización para la migración **Apigee OPDK → Apigee X** de Claro CENAM.

El API proxy `poc-api` (basepath `/poc/v1`) y toda su configuración por ambiente viven como código en este repositorio. El modelo es **una rama por ambiente**:

| Rama | Ambiente Apigee | Despliegue | Aprobación |
|---|---|---|---|
| `develop` | `dev` | Automático al hacer merge de un PR | No |
| `qa` | `qa` | Al hacer merge del PR `develop → qa` | Sí (environment `qa`) |
| `main` | `prod` | Al hacer merge del PR `qa → main` | Sí (environment `prod`) |

- **Ninguna de las tres ramas acepta push directo.** Todo cambio entra por PR con los checks en verde.
- El bundle se **construye una sola vez** en DEV. QA y PROD despliegan **la misma revisión de Apigee**: mismo bundle y mismo sha256, sin reempaquetar.
- La versión semántica (`vX.Y.Z`) se crea al desplegar en QA, según el label del PR.
- El **rollback** a la revisión N-1, o a una revisión indicada, se lanza a demanda e incluye validación posterior.

```mermaid
flowchart LR
    F[rama feature] -->|PR + CI| D1

    subgraph DEV["develop → Apigee dev (deploy-dev.yml)"]
        D1[CI: apigeelint, xmllint,<br/>JSON Schema, gitleaks] --> D2[build único<br/>bundle + sha256] --> D3[deploy revisión N<br/>+ pytest] --> D4[release.json<br/>+ comentario]
    end

    D4 -->|"PR develop → qa<br/>label release:*"| Q0

    subgraph QA["qa → Apigee qa (deploy-qa.yml)"]
        Q0[verificar sha256<br/>y contenido = develop] --> QG{{gate<br/>environment qa}} --> Q1[deploy MISMA<br/>revisión N + pytest] --> Q2[tag vX.Y.Z<br/>+ trazabilidad]
    end

    Q2 -->|PR qa → main| P0

    subgraph PROD["main → Apigee prod (deploy-prod.yml)"]
        P0[verificar tag y<br/>release de QA] --> PG{{gate<br/>environment prod}} --> P1[deploy MISMA<br/>revisión N + pytest]
    end

    R([rollback.yml<br/>a demanda]) -. "N-1 o revisión indicada<br/>+ validación X-Revision" .-> DEV
    R -.-> QA
    R -.-> PROD
```

## Prerrequisitos

### Apigee X

- Organización de Apigee X con los ambientes **`dev`** y **`qa`** (y **`prod`** cuando se habilite), cada uno en un **environment group distinto**:

  | Ambiente | Environment group | Estado |
  |---|---|---|
  | `dev` | `eval-group` | Activo |
  | `qa` | `qa-group` | Activo |
  | `prod` | *(por definir)* | Pendiente: el pipeline ya está preparado (ver [Habilitar prod](#habilitar-prod)) |

- **Service account** de GCP con los roles `roles/apigee.admin` y `roles/apigee.deployer` sobre el proyecto de Apigee. Su llave JSON se guarda como secret de GitHub y nunca se versiona.
  - La acción `apigee-setup` documenta en comentarios cómo cambiar a **Workload Identity Federation**, que elimina la llave JSON.

### GitHub

**Protección de ramas:** el ruleset `ramas-por-ambiente` aplica a `develop`, `qa` y `main`:

- exige PR para todo cambio, sin push directo y sin bypass;
- bloquea el borrado de las ramas y el force-push;
- solo permite merge commit;
- exige los checks `validar` y `flujo de ramas` del CI. Este último valida el orden `develop → qa → main`, el label de versión de los PR hacia `qa` y que lo que llega a `main` ya se haya desplegado en QA.

**Environments:**

| Environment | Rama permitida | Reglas de protección |
|---|---|---|
| `dev` | `develop` | Ninguna (despliegue automático) |
| `qa` | `qa` | *Required reviewers* (gate de aprobación) |
| `prod` | `main` | *Required reviewers* (gate de aprobación) |

**Labels** para los PR `develop → qa`, uno por PR: `release:major`, `release:minor` y `release:patch`.

**Secrets y variables (nombres exactos):**

| Nombre | Tipo | Alcance | Uso |
|---|---|---|---|
| `GCP_SA_KEY` | Secret | Repositorio | Llave JSON del service account de Apigee |
| `APIGEE_ORG` | Variable | Repositorio | ID de la organización de Apigee X |
| `BACKEND_APIKEY` | Secret | Environments `dev`, `qa`, `prod` | Credencial del backend; se guarda en el KVM encriptado de cada ambiente |
| `API_BASE_URL` | Variable | Environments `dev`, `qa`, `prod` | Hostname del environment group de cada ambiente |
| `TAG_TOKEN` | Secret | Environment `qa` | PAT fine-grained, solo para este repo, con *Contents* y *Workflows*: *Read and write*. Solo publica el tag semántico (ver [Seguridad](#seguridad)). |
| `PROD_ENABLED` | Variable | Environment `prod` | `true` activa el deploy a Apigee prod. Mientras no valga `true`, `deploy-prod.yml` hace el gate y las verificaciones, pero omite los pasos que tocan Apigee. |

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
  - Git y [GitHub CLI](https://cli.github.com/) (`gh`) para abrir PRs y seguir el pipeline;
  - opcional: `apigeelint`, `xmllint` y `actionlint` para validar antes del PR.

## Cómo ejecutar el pipeline

### 1. Cambio → DEV

```powershell
git switch -c feature/mi-cambio develop
# ... cambios ...
git push -u origin feature/mi-cambio
gh pr create --base develop --title "feat: mi cambio" --body "..."
gh pr merge --merge          # cuando validar y flujo de ramas estén en verde
gh run watch $(gh run list --workflow deploy-dev.yml --limit 1 --json databaseId --jq '.[0].databaseId')
```

El merge en `develop` dispara **Deploy DEV**, que corre CI, build, deploy en `dev`, pruebas y trazabilidad.

### 2. DEV → QA

```powershell
gh pr create --base qa --head develop --title "release: ..." --label release:minor --body "..."
gh pr merge <pr> --merge
```

- El check `flujo de ramas` muestra en su resumen la versión que se va a crear, por ejemplo `v1.1.0 + minor → v1.2.0`.
- El merge dispara **Deploy QA**:
  1. ubica el Deploy DEV del código y verifica el sha256;
  2. se detiene en el gate del environment `qa` (*Review deployments* → `qa` → *Approve and deploy*);
  3. despliega la misma revisión y corre las pruebas;
  4. crea el tag `vX.Y.Z` y publica la trazabilidad en el commit y en el PR.

### 3. QA → PROD

```powershell
gh pr create --base main --head qa --title "release: vX.Y.Z" --body "..."
gh pr merge <pr> --merge
```

- El check `flujo de ramas` solo deja pasar commits de `qa` que tengan un Deploy QA exitoso y su tag.
- El merge dispara **Deploy PROD**:
  1. verifica la versión y la revisión contra el release de QA;
  2. se detiene en el gate del environment `prod`;
  3. despliega la misma revisión, o lo omite con aviso mientras `PROD_ENABLED` no sea `true`.

### 4. Rollback (a demanda)

Se lanza **desde la rama del ambiente**:

```powershell
# N-1: la mayor revisión menor que la activa
gh workflow run rollback.yml --ref qa -f environment=qa

# A una revisión concreta (también sirve para volver hacia adelante: roll-forward)
gh workflow run rollback.yml --ref develop -f environment=dev -f revision=6
```

- `qa` y `prod` pasan por el gate de aprobación.
- Un rollback en `prod` falla mientras `PROD_ENABLED` no sea `true`.

> **Nota:** las revisiones 1 a 3 de `poc-api` usan nombres de target server y KVM de otra PoC de la organización. No hagas rollback a ellas.

### Habilitar prod

1. Crear el ambiente `prod` en Apigee y asociarlo a su environment group.
2. Revisar `config/prod/env.json` y ajustar el host del backend productivo.
3. Cargar los valores del environment `prod` en GitHub:
   ```powershell
   gh secret   set BACKEND_APIKEY --env prod --body "<valor>"
   gh variable set API_BASE_URL  --env prod --body "https://<host-prod>"
   gh variable set PROD_ENABLED  --env prod --body "true"
   ```

## Mapeo capacidad → implementación

Las 11 capacidades del documento de lineamientos de la PoC. **(C)** marca las capacidades críticas.

| # | Capacidad | Archivo(s) | Workflow / job / step |
|---|---|---|---|
| 1 (C) | Control de versiones del API proxy y sus configuraciones | `apiproxy/`, `config/<env>/env.json`, `.gitignore`, `.gitattributes`; ramas `develop`, `qa` y `main` protegidas por ruleset; tags `vX.Y.Z` | `ci.yml` → `flujo de ramas`. `deploy-qa.yml` → `deploy qa` → *Tag semantico sobre el commit de qa*. |
| 2 | Validación automática del artefacto antes del despliegue | `.github/workflows/ci.yml`, `schemas/env.schema.json` | `ci.yml` → `validar`: *apigeelint*, *xmllint*, *JSON Schema*, *gitleaks*, *Build del bundle*. Cualquier error bloquea el PR y el pipeline. |
| 3 (C) | Despliegue automatizado en DEV | `.github/workflows/deploy-dev.yml`, `.github/actions/apigee-setup/action.yml`, `scripts/config-env.sh` | `deploy-dev.yml` (merge a `develop`) → `ci` → `deploy dev`: *Importar y desplegar el bundle* |
| 4 | Prueba de invocación del API desplegado | `tests/test_invoke.py`, `tests/requirements.txt`, `scripts/config-product.sh` | *Pruebas de invocacion* en `deploy dev`, `deploy qa`, `deploy prod` y `rollback`. Verifica 200, payload, headers y revisión, más un caso 401 sin API key. |
| 5 (C) | Promoción controlada del mismo artefacto DEV → QA | `.github/workflows/deploy-qa.yml` | `preparar`: verifica que el contenido de `qa` sea igual al de `develop`, el sha256 y `release.json` del Deploy DEV. `deploy qa`: gate del environment `qa`; *Desplegar en QA la misma revision probada en DEV*, sin reempaquetar. Continúa hacia prod en `deploy-prod.yml`. |
| 6 | Parametrización diferenciada por ambiente | `config/dev/env.json`, `config/qa/env.json`, `config/prod/env.json`, `apiproxy/targets/default.xml` (target server por nombre) | Variables y secrets por environment (`API_BASE_URL`, `BACKEND_APIKEY`). `scripts/config-env.sh`: target server y KVM de cada ambiente. |
| 7 | Gestión de proxy, policies, KVM, target server y API product | `apiproxy/` (6 policies: SpikeArrest, VerifyAPIKey, Quota, KVM, 2 AssignMessage), `scripts/config-env.sh`, `scripts/config-product.sh` | *Configurar ambiente (target server y KVM)*, *Importar y desplegar*, *Configurar producto, developer y app* |
| 8 (C) | Manejo seguro de credenciales | `.github/actions/apigee-setup/action.yml`, `scripts/*.sh`, `apiproxy/policies/KVM-GetBackendKey.xml`, `.gitignore` | GitHub Secrets por environment, KVM encriptado (`private.*`), `::add-mask::`, salidas descartadas, gitleaks en CI. Ver [Seguridad](#seguridad). |
| 9 | Trazabilidad commit → workflow → revisión | `apiproxy/policies/AM-SetResponse.xml` (`X-Build-SHA`, `X-Revision`), `release.json` | *Trazabilidad* en cada deploy y en el rollback: comentario en el commit y en el PR con run, revisión, versión y sha256. Artefactos `release`, `release-qa` y `evidencias-prod`. Deployments del environment. Tag anotado con revisión y build. |
| 10 (C) | Rollback a una revisión anterior y validación | `.github/workflows/rollback.yml` | `validar rama` → `rollback`: *Calcular revision destino* (N-1), *Redesplegar revision destino*, *Pruebas de invocacion*, *Validar que responde la revision destino* (`X-Revision` y `X-Build-SHA`) |
| 11 | Entrega de logs y evidencias | `.github/workflows/*.yml` (steps *Publicar evidencias*) | Artefactos `evidencias-dev`, `evidencias-qa`, `evidencias-prod` y `evidencias-rollback-<env>` (JUnit XML, respuestas, JSON), con retención de 90 días. Resumen de cada run en `GITHUB_STEP_SUMMARY`. |

## Seguridad

Los secretos **nunca están en el código ni aparecen en los logs**. Lo garantizan varias capas:

1. **Nada sensible en el repositorio.**
   - La llave del service account y las credenciales del backend solo existen como GitHub Secrets.
   - `.gitignore` excluye `sa-*.json`, `*.key` y `.env`.
   - El CI ejecuta **gitleaks** en cada PR y build, y falla si detecta un secreto.
2. **Secrets acotados por environment y por rama.**
   - `BACKEND_APIKEY` y `TAG_TOKEN` están definidos en un environment.
   - Cada environment solo acepta jobs de su rama (`dev` ← `develop`, `qa` ← `qa`, `prod` ← `main`).
   - En `qa` y `prod`, el job recibe los secrets solo después de la aprobación.
3. **Cambios solo por PR.**
   - El ruleset impide el push directo y el force-push a `develop`, `qa` y `main`.
   - Nadie puede saltarse la validación ni el orden de promoción.
4. **Enmascaramiento explícito.** GitHub ya oculta los valores de los secrets. Además, todo valor sensible que se *genera* durante el run se registra con `::add-mask::` antes de cualquier otra salida, así que si llegara a imprimirse aparecería como `***`:
   - el access token de GCP;
   - la API key de la app de Apigee;
   - el `TAG_TOKEN` y su header de autenticación.
5. **Salidas descartadas.** Los comandos de `apigeecli` cuya respuesta incluye un secreto envían stdout y stderr a `/dev/null`:
   - entradas del KVM;
   - creación de apps;
   - actualización de keys.
6. **Secreto cifrado en Apigee.**
   - La credencial del backend se guarda en un **KVM encriptado** de ambiente (`poc-api-config`).
   - El proxy la lee en una variable `private.*`, que Apigee no muestra en trace/debug.
   - El proxy elimina la API key del cliente antes de llamar al backend (`AM-SetBackendRequest`).
7. **Sin inyección en scripts.** Los inputs, outputs, labels y nombres de rama se pasan a los scripts por `env:` y nunca se interpolan con `${{ }}` dentro de `run:`. Los valores se validan con expresiones regulares (revisión numérica, `vX.Y.Z`).
8. **Mínimo privilegio en tokens.**
   - Los permisos del `GITHUB_TOKEN` se declaran por workflow y por job.
   - `TAG_TOKEN` es un PAT fine-grained, limitado a este repositorio, que se usa **solo** en el `git push` del tag. Hace falta porque el `GITHUB_TOKEN` no puede crear tags sobre commits que traen cambios en `.github/workflows/`. Antes de desplegar, un `git push --dry-run` verifica que tiene permiso de escritura.
9. **Aislamiento en una organización compartida.**
   - Los recursos propios (`poc-api-*`) llevan la marca `managed-by:poc-api-cicd`, en la descripción del target server y en una entrada del KVM.
   - Los scripts se niegan a modificar un recurso existente que no tenga esa marca.

## Estructura del repositorio

```
.
├── .github/
│   ├── actions/
│   │   └── apigee-setup/action.yml   # Autenticación GCP (token enmascarado) + apigeecli
│   └── workflows/
│       ├── ci.yml                    # PR: lint, validación, gitleaks, build y flujo de ramas
│       ├── deploy-dev.yml            # develop: CI + deploy a dev + pruebas + trazabilidad
│       ├── deploy-qa.yml             # qa: misma revisión de DEV, gate, pruebas y tag
│       ├── deploy-prod.yml           # main: misma revisión de QA, gate (deploy si PROD_ENABLED)
│       └── rollback.yml              # Rollback / roll-forward con validación
├── apiproxy/                         # API proxy poc-api (basepath /poc/v1)
│   ├── poc-api.xml
│   ├── policies/                     # SpikeArrest, VerifyAPIKey, Quota, KVM, AssignMessage x2
│   ├── proxies/default.xml
│   └── targets/default.xml           # LoadBalancer -> target server poc-api-backend
├── config/
│   ├── dev/env.json                  # Target server, KVM, product y app de DEV
│   ├── qa/env.json                   # Ídem para QA
│   └── prod/env.json                 # Ídem para PROD (preparado)
├── schemas/env.schema.json           # JSON Schema de config/<env>/env.json
├── scripts/
│   ├── config-env.sh                 # Target server + KVM encriptado (con marca de propiedad)
│   ├── config-product.sh             # API product, developer, app y API key (enmascarada)
│   └── next-version.sh               # Siguiente vX.Y.Z según major|minor|patch
├── tests/
│   ├── requirements.txt
│   └── test_invoke.py                # Pruebas de invocación (pytest)
├── .gitattributes                    # LF en scripts/YAML/XML/JSON
└── .gitignore
```
