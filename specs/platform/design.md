# Plataforma base — Diseño técnico

- **Requisitos:** [README.md](README.md)
- **Responsable:** analyst-programmer (escribe), architect (revisa)
- **Issues:** #3 (diseño), padre #1; #48 (Garage en lugar de MinIO)

## Resumen

Se crea el proyecto Next.js (App Router + TypeScript estricto) con las herramientas oficiales (`create-next-app`, `shadcn init`, `prisma init`), sin modelos de negocio todavía. Se añaden `docker-compose.yml` (PostgreSQL, Garage, Mailpit) para desarrollo local y `docker-compose.prod.yml` con el contenedor de la aplicación para la demo. La validación de variables de entorno se hace una vez, al arrancar el servidor, con un esquema Zod cargado desde `instrumentation.ts`. Se expone `GET /api/health` para comprobar base de datos y almacenamiento. La CI (`tests.yml`) se reescribe para Node/Next.js; `deploy.yml` se adapta para usar el fichero `docker-compose.prod.yml` y para generar `.env` a partir de `.env.example` y del environment `ionosL1` de GitHub, pero mantiene el runner propio y la estrategia ya existentes (ver [Despliegue](#despliegue)). Cada módulo posterior añade sus propias variables de entorno, dependencias, modelos y migraciones; este módulo no las incluye.

## Modelo de datos

```prisma
// prisma/schema.prisma — solo los bloques base; sin modelos todavía
datasource db {
  provider = "postgresql"
  url      = env("DATABASE_URL")
}

generator client {
  provider = "prisma-client-js"
}
```

- Sin modelos ni migraciones en este módulo: `tenancy-auth` (#4) añade `Organization`/`User` y la primera migración real.
- `npm run db:migrate` ejecuta `prisma migrate deploy`: con el esquema vacío no aplica nada y termina en 0, lo que ya cumple RF-PLT-02 (el comando existe y no falla). Para crear migraciones nuevas durante el desarrollo de otros módulos se usa `npx prisma migrate dev --name <nombre>` directamente (no hace falta un script propio).
- `package.json` incluye `"postinstall": "prisma generate"` para que el cliente de Prisma se regenere tras `npm install` (por ejemplo, en la imagen Docker).
- `package.json` también declara `"prisma": { "seed": "tsx prisma/seed.ts" }` para que `npx prisma db seed` (invocado por `npm run db:seed`) sepa qué script ejecutar. No se añade `prisma.config.ts`: no hace falta ninguna opción que ese fichero resuelva y que `package.json` no cubra ya.

## Estructura de ficheros

| Capa | Ruta | Responsabilidad |
| --- | --- | --- |
| Configuración | `package.json`, `tsconfig.json`, `next.config.ts`, `tailwind.config.ts`, `postcss.config.mjs`, `eslint.config.mjs`, `components.json` | Generados por `create-next-app`/`shadcn init`; `next.config.ts` añade `output: "standalone"`. |
| Entorno | `src/lib/env.ts` | Esquema Zod y carga de variables de entorno (`loadEnv`, `getEnv`). |
| Arranque | `instrumentation.ts` (raíz del proyecto) | Llama a `getEnv()` una vez por instancia del servidor; si falla, el proceso no arranca. Exporta `onRequestError`, que registra los errores no capturados (RNF-PLT-05). |
| Servicio | `src/server/platform/error-log.ts` | Construye y escribe la línea JSON de un error del servidor (`buildRequestErrorLog`, `logRequestError`). |
| Prisma | `prisma/schema.prisma`, `prisma/seed.ts`, `src/server/db/client.ts` | Esquema base, seed placeholder, cliente Prisma singleton. |
| Servicio | `src/server/platform/health.service.ts` | Comprobación de base de datos y almacenamiento (`checkHealth`). |
| Entrada | `src/app/api/health/route.ts` | `GET` que llama al servicio y traduce el resultado a HTTP. |
| Interfaz | `src/app/layout.tsx`, `src/app/page.tsx`, `src/app/globals.css` | Layout raíz y página de inicio mínima (placeholder de la demo). |
| CI/CD | `.github/workflows/tests.yml`, `.github/workflows/deploy.yml`, `docker-compose.yml`, `docker-compose.prod.yml`, `Dockerfile`, `.dockerignore` | Integración continua y despliegue. |
| Documentación | `.env.example`, `README.md` (raíz) | Variables de entorno de ejemplo y guía de arranque en menos de 15 minutos (RNF-PLT-04). |

## Contratos

### Endpoints

| Método | Ruta | Rol | Entrada | Respuestas |
| --- | --- | --- | --- | --- |
| GET | `/api/health` | público (uso interno de monitorización, sin datos sensibles) | — | 200 `HealthCheckResult` (`status: "ok"`), 503 `HealthCheckResult` (`status: "error"`) |

### Funciones

```ts
// src/lib/env.ts
export const envSchema: z.ZodObject<{
  NODE_ENV: z.ZodDefault<z.ZodEnum<["development", "test", "production"]>>;
  PORT: z.ZodDefault<z.ZodNumber>;
  DATABASE_URL: z.ZodString; // debe ser una URL postgresql://...
  S3_ENDPOINT: z.ZodString;  // URL, p. ej. http://localhost:9000
  S3_REGION: z.ZodDefault<z.ZodString>;
  S3_ACCESS_KEY: z.ZodString;
  S3_SECRET_KEY: z.ZodString;
  S3_BUCKET: z.ZodString;
  S3_FORCE_PATH_STYLE: z.ZodDefault<z.ZodBoolean>;
}>;

export type Env = z.infer<typeof envSchema>;

/** Valida `source` contra envSchema. Lanza Error con un mensaje que
 *  incluye el nombre y el motivo de cada variable inválida o ausente. */
export function loadEnv(source?: NodeJS.ProcessEnv): Env;

/** Devuelve el resultado cacheado de loadEnv(process.env); solo lo
 *  calcula la primera vez que se llama en el proceso. */
export function getEnv(): Env;
```

```ts
// instrumentation.ts
export function register(): void; // llama a getEnv(); deja que el error de loadEnv se propague y pare el arranque
export function onRequestError(error: unknown, request: RequestErrorRequest, context: RequestErrorContext): void; // delega en logRequestError
```

```ts
// src/server/platform/error-log.ts
// Subconjunto de los argumentos de onRequestError de Next.js que se usan.
export type RequestErrorRequest = { method: string };
export type RequestErrorContext = { routePath: string; routeType: string; renderSource?: string };

export type RequestErrorLog = {
  level: "error";
  event: "request_error";
  time: string;          // ISO 8601
  method: string;        // GET, POST...
  route: string;         // plantilla: context.routePath, nunca request.path
  routeType: string;     // "render" | "route" | "action" | "middleware"
  renderSource?: string;
  name: string;          // error.name, o "NonError" si no es un Error
  code?: string;         // error.code si es string (Prisma "P2002", Node "ECONNREFUSED")
  digest?: string;       // el código que muestra la página de error de Next
  stack?: string[];      // solo líneas "at ...", máximo 10; sin la primera línea (que lleva el mensaje)
};

export function buildRequestErrorLog(error: unknown, request: RequestErrorRequest, context: RequestErrorContext, now?: Date): RequestErrorLog;
export function logRequestError(error: unknown, request: RequestErrorRequest, context: RequestErrorContext): void; // console.error(JSON.stringify(...)); nunca lanza
```

```ts
// src/server/db/client.ts
export const prisma: PrismaClient; // singleton, reutiliza la instancia en `global` durante el hot-reload de `next dev`
```

```ts
// src/server/platform/health.service.ts
export type HealthStatus = "ok" | "error";
export type HealthCheckResult = {
  status: HealthStatus;
  checks: { database: HealthStatus; storage: HealthStatus };
};

/** Comprueba la base de datos (`SELECT 1` con Prisma) y el almacenamiento
 *  (fetch a S3_ENDPOINT con timeout de 2000 ms; cualquier respuesta HTTP,
 *  incluida un 403 de Garage, cuenta como "ok"; un error de red cuenta
 *  como "error"). Las comprobaciones son inyectables para los tests. */
export async function checkHealth(
  checkDatabase?: () => Promise<boolean>,
  checkStorage?: () => Promise<boolean>,
): Promise<HealthCheckResult>;
```

```ts
// src/app/api/health/route.ts
export async function GET(): Promise<Response>;
// NextResponse.json(result, { status: result.status === "ok" ? 200 : 503 })
```

## Flujos

```mermaid
sequenceDiagram
  participant Next as Next.js (boot)
  participant Env as src/lib/env.ts
  participant Mon as Monitorización
  participant API as /api/health
  participant Health as health.service.ts
  participant DB as PostgreSQL
  participant S3 as Garage

  Next->>Env: register() -> getEnv()
  Env-->>Next: Env válido (o Error que detiene el arranque)
  Mon->>API: GET /api/health
  API->>Health: checkHealth()
  Health->>DB: SELECT 1
  Health->>S3: fetch(S3_ENDPOINT)
  Health-->>API: HealthCheckResult
  API-->>Mon: 200 ok | 503 error
```

## Errores

| Error de dominio | HTTP | Mensaje en la interfaz |
| --- | --- | --- |
| Variable de entorno ausente o inválida (`loadEnv`) | — (el proceso no arranca) | Error de servidor en el log de arranque: `Variables de entorno inválidas: <campo>: <motivo>`. No es una respuesta HTTP porque ocurre antes de que el servidor acepte tráfico. |
| Base de datos o almacenamiento no disponibles (`checkHealth`) | 503 | No aplica interfaz: es un endpoint de monitorización, no se muestra al usuario final. |

## Seguridad y privacidad

- `/api/health` no requiere rol ni filtra por organización: no expone datos de negocio, solo un estado `ok`/`error` por dependencia.
- Ninguna variable de entorno ni su valor se registra en logs; `loadEnv` solo informa del **nombre** del campo inválido, nunca de su valor.
- `.env.example` no contiene secretos reales (placeholders tipo `changeme`).
- En producción, las credenciales de PostgreSQL y Garage no son las de desarrollo: salen de los secrets del environment `ionosL1` (ver [Despliegue](#despliegue)). El `.env` generado en el servidor tiene permisos `600` y el paso que lo crea solo registra en el log los **nombres** de las variables sustituidas, nunca sus valores.
- Sin datos personales en este módulo: no hay entidades de negocio todavía.
- Registro de errores (RNF-PLT-05): `logRequestError` no escribe el mensaje del error (los errores de Prisma o de validación pueden llevar valores introducidos por el usuario), ni `request.path` (lleva tokens de invitación y query string), ni cabeceras. La ruta sale de `context.routePath`, que es la plantilla (`/invite/[token]`). Para relacionar un fallo visto en pantalla con su línea del log se usa el `digest`.

## Despliegue

El despliegue lo hace `.github/workflows/deploy.yml` en el runner propio `ionos-l1-docker`, sobre un checkout persistente en `SOURCE_PATH`. El job declara `environment: ionosL1` para tener acceso a los secrets y variables de ese environment.

### Generación de `.env`

GitHub Actions no inyecta los secrets ni las variables como variables de entorno de los pasos: hay que referenciarlos. El paso "Generate .env from .env.example" (`actions/github-script`) recibe todos de una vez como JSON (`toJSON(secrets)` y `toJSON(vars)`) y:

1. Lee `.env.example` del checkout línea a línea.
2. Conserva comentarios y líneas en blanco tal cual.
3. Para cada línea `CLAVE=valor`, si `CLAVE` existe como secret se usa su valor; si no, como variable; si no existe en ninguno, se deja el valor de `.env.example`.
4. Escribe el resultado en `SOURCE_PATH/.env` con permisos `600`. Un valor con saltos de línea hace fallar el paso.

Decisiones:

- `.env.example` se **copia**, no se renombra: es un fichero versionado y, si se moviera, el siguiente `git pull` del checkout persistente fallaría o dejaría de encontrarlo.
- La lista de variables la define `.env.example`: un módulo que añade una variable nueva solo tiene que añadirla allí y crear el secret o la variable con el mismo nombre en `ionosL1`; `deploy.yml` no cambia.
- Los valores se escriben sin comillas (`CLAVE=valor`). Docker Compose interpola `$` en `.env`, así que los secrets no deben contener `$`.

Secrets obligatorios en `ionosL1`: `S3_ACCESS_KEY`, `S3_SECRET_KEY` (`S3_ACCESS_KEY` con formato `GK` + 24 hexadecimales y `S3_SECRET_KEY` con 64 hexadecimales, el formato que exige `garage key import`) y `POSTGRES_PASSWORD` (solo letras, números, `-` y `_`, porque va dentro de `DATABASE_URL`). Opcionales: `POSTGRES_USER`, `POSTGRES_DB`, `S3_BUCKET`, `S3_REGION`. `SOURCE_PATH` sigue siendo un secret propio del workflow.

### `docker-compose.prod.yml`

Se combina con `docker-compose.yml` (`-f docker-compose.yml -f docker-compose.prod.yml`) y Docker Compose lee el mismo `.env` para interpolar `${...}`, de modo que la app y cada servicio comparten credenciales:

| Servicio | Variables | Origen |
| --- | --- | --- |
| `app` | `NODE_ENV=production`, `S3_ENDPOINT=http://garage:3900`, `S3_FORCE_PATH_STYLE=true`, `DATABASE_URL=postgresql://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/${POSTGRES_DB}` | Fijadas en el fichero; pisan las de `.env` para que la app use siempre los nombres de servicio de la red interna de Docker, nunca `localhost`. El resto (`S3_ACCESS_KEY`, `S3_SECRET_KEY`, `S3_BUCKET`, `S3_REGION`) llega por `env_file: .env`. |
| `garage` | `GARAGE_RPC_SECRET=${GARAGE_RPC_SECRET:?...}` (pisa el `rpc_secret` fijo de desarrollo del `garage.toml`; 64 hexadecimales). Garage no tiene usuario root; la clave S3 se crea en `garage-init`. `ports: []`. `networks: [default]` (solo la red del proyecto) | `.env` |
| `garage-init` | `S3_ACCESS_KEY=${S3_ACCESS_KEY:?...}`, `S3_SECRET_KEY=${S3_SECRET_KEY:?...}`, `S3_BUCKET`, `GARAGE_RPC_SECRET=${GARAGE_RPC_SECRET:?...}`. `networks: [default]` | `.env` (en `docker-compose.yml` tienen por defecto las credenciales fijas de desarrollo; en producción se exigen) |

**Aislamiento de la RPC de Garage (revisión #48).** El `rpc_secret` fijo del `garage.toml` está en el repositorio y solo vale en local y pruebas. En producción propia, `garage` y `garage-init` van **solo en la red por defecto del proyecto**, sin unirse a `${SHARED_NETWORK}`: así ningún contenedor de la red compartida alcanza el puerto RPC 3901 ni puede administrar el clúster, y tampoco choca el nombre `garage` con el `shared-garage` de esa red. Solo `app` se une a las dos redes y llega a Garage por el alias de servicio `garage` de la red del proyecto. `GARAGE_RPC_SECRET` se pasa desde `.env` (nueva variable en `.env.example`, con el valor de desarrollo por defecto; en el servidor se sustituye por un secreto propio). Con `COMPOSE_PROFILES=none` no cambia nada.
| `postgres` | `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` (por defecto `formia` salvo la contraseña); el healthcheck usa `$POSTGRES_USER` | `.env` |

- Solo `app` publica puerto, y solo en `127.0.0.1:${APP_PORT:-3000}` (el tráfico externo entra por nginx); PostgreSQL, Garage y Mailpit quedan en la red interna (`ports: []`).
- Servicios propios o externos: `postgres` y `garage` (y `garage-init`) llevan los perfiles `postgres` y `garage` (definidos en `docker-compose.yml`, así que valen también en local), y `COMPOSE_PROFILES` (en `.env`) decide cuáles arrancan (`none` = ninguno; `.env.example` trae `postgres,garage`, de modo que RF-PLT-01 se mantiene). `scripts/test-stack.sh` activa los perfiles explícitamente para no depender de `.env`. La app construye `DATABASE_URL` con `${POSTGRES_HOST:-formia-postgres}:${POSTGRES_PORT:-5432}` y toma `S3_ENDPOINT` de `${S3_DOCKER_ENDPOINT:-http://garage:3900}`, de modo que con servicios externos basta con cambiar esas variables. La app se une además a la red Docker externa `${SHARED_NETWORK:-gallegovela-shared}`, donde corren los servicios del servidor; el PostgreSQL propio usa el alias `formia-postgres` porque esa red ya tiene un `postgres`. La app no declara `depends_on` de `postgres` ni `garage`, porque `docker-compose` v1 falla si una dependencia está desactivada por perfil; `restart: unless-stopped` cubre el arranque.
- `S3_ACCESS_KEY`, `S3_SECRET_KEY` y `POSTGRES_PASSWORD` usan `${VAR:?mensaje}`: si faltan, `docker-compose` falla antes de arrancar con un mensaje claro.
- PostgreSQL solo aplica sus credenciales al inicializar un volumen vacío. Si `postgres-data` ya existe con otras credenciales, hay que cambiarlas a mano o recrear el volumen (con pérdida de datos). En Garage, `garage-init` importa la clave `S3_ACCESS_KEY`/`S3_SECRET_KEY` en cada ejecución; si el volumen `garage-data` ya tiene una clave `formia-dev` con otro valor, hay que recrear el volumen.
- El bucket `S3_BUCKET` lo crea `garage-init` (ver [Garage](#garage-almacenamiento-s3-48)).
- Las URLs firmadas de fotos y firmas las abre el navegador, que no puede llegar a `http://garage:3900`. Lo resuelve `S3_PUBLIC_ENDPOINT` ([file-storage](../file-storage/design.md)): el despliegue lo expone con HTTPS (proxy inverso hacia Garage).
- Con `COMPOSE_PROFILES=none` (Garage compartido del servidor, creado por `scripts/create.sh`) no cambia nada: ni `garage` ni `garage-init` arrancan.

## Tests

| Criterio | Tipo | Fichero |
| --- | --- | --- |
| CA-PLT-01 | Playwright | `e2e/platform-smoke.spec.ts` — arranca la app con `npm run dev` (vía `webServer` de `playwright.config.ts`) y comprueba que `GET /` responde 200. |
| CA-PLT-02 | Verificación de configuración de CI, no test de repositorio | `.github/workflows/tests.yml` incluye el paso `npm run typecheck`; se verifica observando que la CI falla ante un error de tipos introducido deliberadamente en un PR de prueba (no se deja ese error en el código). |
| CA-PLT-03 | Vitest | `src/lib/env.test.ts` — `loadEnv({ ...válido, DATABASE_URL: undefined })` lanza `Error` cuyo mensaje incluye `DATABASE_URL`; con todas las variables presentes y válidas, `loadEnv` devuelve el objeto esperado. |
| CA-PLT-04 | Vitest | `src/server/platform/health.service.test.ts` — `checkHealth` con las dos comprobaciones en `true` devuelve `status: "ok"`; con cualquiera en `false` devuelve `status: "error"` y marca solo el campo correspondiente. |
| CA-PLT-05 | Vitest | `src/server/platform/error-log.test.ts` — `buildRequestErrorLog` con un `Error` con mensaje, `digest`, `code` y pila devuelve la plantilla de ruta, `name`, `code`, `digest` y solo las líneas `at`; el JSON resultante no contiene el mensaje ni el valor del parámetro. Con un valor que no es `Error` devuelve `name: "NonError"`. `logRequestError` escribe una sola línea con `console.error`. |
| CA-PLT-06 a CA-PLT-09 | Plan de pruebas (comandos, sin test de repositorio) | `specs/platform/test-plan.md` (PP-PLT-01 a PP-PLT-04). Los tests de almacenamiento de CA-PLT-07 ya existen en `src/server/storage/*.integration.test.ts` y en los e2e de fotos y firmas; solo cambian sus valores por defecto de endpoint y credenciales. |
| RF-PLT-08 (endpoint) | Vitest | `src/app/api/health/route.test.ts` — mockea `checkHealth` y comprueba que la respuesta tiene el código HTTP esperado (200/503) y el cuerpo JSON correcto. |

## Pruebas en contenedores

Las etapas `develop`, `testPR` y `module-test` del pipeline prueban la rama dentro de contenedores, en el runner `ionos-l1-test`. El Docker de ese runner es un contenedor auxiliar Docker-in-Docker, aislado del Docker de la máquina, así que las pruebas no pueden tocar la demo desplegada. El mismo entorno funciona en local con Docker.

| Fichero | Papel |
| --- | --- |
| `docker-compose.test.yml` | Se combina con `docker-compose.yml`. Añade `web` (la imagen de producción construida desde la rama; no se llama `app` porque Chromium fuerza HTTPS en `.app`), `tests` (código de la rama + dependencias de desarrollo + Chromium) y reutiliza `garage-init` (prepara el almacenamiento, definido en `docker-compose.yml`). Quita los puertos publicados (`ports: !reset []`, Compose ≥ 2.24.4). |
| `Dockerfile.test` (+ `Dockerfile.test.dockerignore`) | Imagen de `tests`: `node:22-bookworm`, `npm ci` y `npx playwright install --with-deps chromium`, con la versión de Playwright del lockfile. |
| `scripts/test-stack.sh` | `up`, `run`, `logs` y `down`; expuesto como `npm run test:stack:*`. Aísla cada ejecución con `COMPOSE_PROJECT_NAME` (por defecto `formia-test`). |

Funcionamiento:

- Las pruebas se ejecutan **dentro** del contenedor `tests` y llegan a los servicios por su nombre (`postgres`, `garage`, `mailpit`, `web`), nunca por `localhost`. Sin puertos publicados, varias ramas se prueban a la vez sin chocar.
- `npm run test:stack:up`: construye las imágenes (también la de Garage), levanta PostgreSQL, Garage y Mailpit, ejecuta `garage-init` (layout, clave y bucket; idempotente, RF-PLT-09), aplica las migraciones (`npm run db:migrate` desde `tests`) y arranca `web` hasta que `/api/health` responde.
- `npm run test:stack:run -- <comando>`: ejecuta cualquier comando en `tests` (`npm test`, `npx playwright test`, `curl -fsS http://web:3000/api/health`…).
- `npm run test:stack:down`: borra contenedores, volúmenes e imágenes de la rama.
- Las variables salen de `.env.example` (sin secretos). `docker-compose.test.yml` sustituye las que apuntan a `localhost` por el nombre del servicio; un módulo que añada a `.env.example` una variable de ese tipo la añade también allí.
- Playwright usa `E2E_BASE_URL` (`http://web:3000`) si está definida; si no, arranca `npm run dev` como hasta ahora.
- En `testPR`, el workflow fusiona antes la última rama principal en la rama de la PR (solo en local): se prueba lo que quedaría al fusionar.
- Todas las imágenes salen de registros públicos con versión fija (RNF-PLT-06): el Docker del runner puede estar vacío y `test:stack:up` las descarga solo. No hay que copiar ninguna imagen a mano.

## Almacenamiento S3 con Garage (#48)

### Decisión: Garage en lugar de MinIO (#48)

MinIO dejó de publicar `minio/minio` en Docker Hub y quay.io; con el Docker del runner vacío, `test:stack:up` fallaba al descargarla y todas las PRs daban `FALLIDO` en `testPR` sin ejecutar el plan. Alternativas valoradas:

| Opción | Decisión |
| --- | --- |
| Copiar la imagen a mano con `docker save \| docker load` | Descartada: se rompe cada vez que se recrea el Docker del runner. |
| Copia propia de MinIO en GHCR | Descartada: imagen congelada sin parches y redistribución AGPL. |
| **Garage** (`dxflrs/garage`, versión fija) | **Elegida**: el servidor de la demo ya usa Garage (`scripts/create.sh`), así que se prueba con lo que se despliega. |

### Garage (almacenamiento S3, #48)

| Fichero | Papel |
| --- | --- |
| `docker/garage/Dockerfile` | `FROM dxflrs/garage:<versión fija> AS garage` y `FROM alpine:<versión fija>` + `COPY --from=garage /garage /usr/local/bin/garage`. La imagen oficial no trae shell (solo el binario), y hacen falta un `healthcheck` y un script de preparación; Garage es un binario estático, funciona en Alpine. Es la única imagen propia, construida desde registros públicos. |
| `docker/garage/garage.toml` | Configuración mínima de un solo nodo (abajo). Versionada; solo vale para desarrollo y pruebas. |
| `docker/garage/init.sh` | Preparación idempotente de layout, clave y bucket (abajo). |

`docker/garage/garage.toml`:

```toml
metadata_dir = "/var/lib/garage/meta"
data_dir = "/var/lib/garage/data"
db_engine = "sqlite"
replication_factor = 1
rpc_bind_addr = "0.0.0.0:3901"
rpc_public_addr = "garage:3901"
rpc_secret = "<64 hexadecimales fijos de desarrollo>"   # se puede pisar con GARAGE_RPC_SECRET

[s3_api]
s3_region = "garage"
api_bind_addr = "0.0.0.0:3900"
```

Servicios en `docker-compose.yml` (los dos con el perfil `garage`):

| Servicio | Definición |
| --- | --- |
| `garage` | `build: docker/garage`, `restart: unless-stopped`, volumen nombrado `garage-data:/var/lib/garage`, `garage.toml` montado en `/etc/garage.toml:ro`, `ports: ["${GARAGE_S3_PORT:-3900}:3900"]` (solo la API S3; la RPC `3901` no se publica; la variable permite probar en un host donde el 3900 está ocupado). `command: ["garage", "-c", "/etc/garage.toml", "server"]`. `healthcheck: garage -c /etc/garage.toml status` (intervalo 5 s, 24 reintentos). Sin consola web: no hace falta en el piloto. |
| `garage-init` | Misma imagen que `garage` (`build: docker/garage`), `restart: "no"`, `depends_on: [garage]` (sin `condition`: `docker-compose` v1 del despliegue no la admite), `entrypoint: ["/bin/sh", "/init.sh"]` con `init.sh` montado. Variables: `S3_ACCESS_KEY`, `S3_SECRET_KEY`, `S3_BUCKET` (por defecto las de desarrollo y `formia`). |

`garage-init` se ejecuta **también en local**: arranca con `docker compose up -d` (perfil `garage` + `depends_on`), termina con código 0 y queda parado. En `test-stack.sh` se lanza explícitamente con `compose run --rm garage-init`.

`init.sh` (POSIX `sh`, `set -eu`; el desarrollador escribe el código, este es el contrato). Todos los comandos de `garage` usan `-c /etc/garage.toml -h garage:3901`:

1. Espera, con reintentos de 1 s y un máximo de 60, a que `garage status` responda (no depende del `healthcheck`).
2. Obtiene el id del nodo con `garage status` (primera columna de la fila del nodo).
3. Si `garage status` muestra el nodo con `NO ROLE ASSIGNED`: `garage layout assign -z dc1 -c 1G <id>` (se ejecuta siempre en ese caso, aunque quedara un `assign` pendiente de una ejecución interrumpida) y `garage layout apply --version <N>`, con `N` = versión actual del layout + 1 (la que indica `garage layout show`; 1 en un clúster nuevo). Después espera, con reintentos de 1 s y un máximo de 60, a que `garage status` ya no muestre `NO ROLE ASSIGNED` para el nodo, de modo que ninguna petición S3 llegue antes de que el layout esté aplicado. Si el nodo ya tiene rol, no hace nada.
4. Si `garage key info "$S3_ACCESS_KEY"` falla: `garage key import --yes "$S3_ACCESS_KEY" "$S3_SECRET_KEY" -n formia-dev`.
5. Si `garage bucket info "$S3_BUCKET"` falla: `garage bucket create "$S3_BUCKET"`.
6. `garage bucket allow --read --write --owner "$S3_BUCKET" --key "$S3_ACCESS_KEY"` (repetirlo no falla).
7. Sale con 0. Si cualquier paso falla, sale con distinto de 0 y muestra el comando fallido.

Variables (`.env.example`; las de `docker-compose.test.yml` en la columna Pruebas):

| Variable | Local (`.env.example`) | Pruebas (`docker-compose.test.yml`) |
| --- | --- | --- |
| `S3_ENDPOINT` | `http://localhost:3900` | `http://garage:3900` |
| `S3_DOCKER_ENDPOINT` | `http://garage:3900` | — |
| `S3_REGION` | `garage` (tiene que coincidir con `s3_region`: si no, 403 en todas las firmas) | `garage` |
| `S3_ACCESS_KEY` | `GK` + 24 hexadecimales fijos de desarrollo | el mismo |
| `S3_SECRET_KEY` | 64 hexadecimales fijos de desarrollo | el mismo |
| `S3_BUCKET` | `formia` | `formia` |
| `COMPOSE_PROFILES` | `postgres,garage` | (lo fuerza `test-stack.sh`) |

Las credenciales de desarrollo no son secretos (solo valen en local y en pruebas) y se documentan en `.env.example` junto con el formato que exige `garage key import`.

`scripts/test-stack.sh`: `--profile garage` en lugar de `--profile minio`; `up` hace `compose up -d --wait postgres garage mailpit`, luego `compose run --rm garage-init`, migraciones y `compose up -d --wait web`. `docker-compose.test.yml`: `garage: ports: !reset []`, `S3_ENDPOINT`, `S3_REGION`, `S3_ACCESS_KEY` y `S3_SECRET_KEY` en `x-test-env`, `web.depends_on.garage` y desaparece `minio-init`.

No cambian: `src/server/storage/` (el adaptador usa `S3_FORCE_PATH_STYLE=true`), los contratos de [file-storage](../file-storage/design.md) ni `GET /api/health` (un 403 de Garage sin firma sigue contando como `ok`).

## Tareas de desarrollo

| Orden | Issue | Tarea | Depende de |
| --- | --- | --- | --- |
| 1 | #3 | Scaffolding: `create-next-app`, `shadcn init`, `prisma init`, dependencias (`zod`, `tsx`, `vitest`, `@playwright/test`), `package.json` con los scripts de CLAUDE.md | — |
| 2 | #3 | `src/lib/env.ts` + `src/lib/env.test.ts`, `.env.example`, `instrumentation.ts` | 1 |
| 3 | #3 | `docker-compose.yml` (Postgres, MinIO, Mailpit; MinIO sustituido por Garage en #48) | — |
| 4 | #3 | `src/server/db/client.ts`, `prisma/schema.prisma` (sin modelos), `prisma/seed.ts` placeholder | 1, 3 |
| 5 | #3 | `src/server/platform/health.service.ts` + test, `src/app/api/health/route.ts` + test | 2, 4 |
| 6 | #3 | `src/app/layout.tsx`, `src/app/page.tsx` (placeholder) | 1 |
| 7 | #3 | `Dockerfile`, `.dockerignore`, `docker-compose.prod.yml` (credenciales desde `.env`), adaptar `deploy.yml` (environment `ionosL1` y generación de `.env`) | 3 |
| 8 | #3 | Reescribir `tests.yml`; `playwright.config.ts`, `vitest.config.ts`, `e2e/platform-smoke.spec.ts` | 2, 4, 5, 6 |
| 9 | #3 | `README.md` raíz con la guía de arranque (RNF-PLT-04) | 1-8 |
| 10 | — | `src/server/platform/error-log.ts` + test, `onRequestError` en `instrumentation.ts` (RNF-PLT-05) | 2 |

## Historial de cambios

- 2026-11-14 — Diseño técnico inicial (#3): estructura del proyecto, validación de entorno, endpoint de salud, docker-compose de desarrollo y producción, y adaptación de la CI existente.
- 2026-11-18 — Corrección del build de la imagen de producción: `/api/health` llama a `connection()` para que Next.js no intente generarla al construir (fallaba sin variables de entorno), y el `Dockerfile` crea `public/` (no existe en el repositorio y la fase final lo copia).
- 2026-11-18 — Pruebas en contenedores: `docker-compose.test.yml`, `Dockerfile.test`, `scripts/test-stack.sh` y `E2E_BASE_URL` en `playwright.config.ts`, para que el pipeline pruebe cada rama en contenedores aislados.
- 2026-11-15 — Correcciones del arquitecto (#3): separada la responsabilidad de `package.json` (`postinstall` y `"prisma": { "seed": ... }`) de `prisma.config.ts` (no se necesita en este módulo) en la sección "Modelo de datos", para que quede claro qué va en cada fichero.
- 2026-11-17 — Despliegue (#3): `deploy.yml` genera `.env` a partir de `.env.example` y de los secrets y variables del environment `ionosL1`; `docker-compose.prod.yml` toma de `.env` las credenciales de PostgreSQL y MinIO y fija los endpoints internos de la app; nuevas variables `POSTGRES_USER`, `POSTGRES_PASSWORD` y `POSTGRES_DB` en `.env.example`. Nueva sección "Despliegue".
- 2026-11-24 — `docker-compose.prod.yml`: PostgreSQL y MinIO se pueden desactivar (perfiles y `COMPOSE_PROFILES`) para usar los servicios del servidor; nuevas variables `COMPOSE_PROFILES`, `POSTGRES_HOST`, `POSTGRES_PORT`, `S3_DOCKER_ENDPOINT`, `SHARED_NETWORK` y `APP_PORT` en `.env.example`.
- 2026-11-24 — Registro mínimo de errores del servidor (RNF-PLT-05): `onRequestError` en `instrumentation.ts` y `src/server/platform/error-log.ts`.
- 2026-12-05 — Revisión del arquitecto (#48): guardia del layout de `init.sh` basado en `NO ROLE ASSIGNED` con espera posterior; en producción `garage` y `garage-init` solo en la red del proyecto y `GARAGE_RPC_SECRET` desde `.env`.
- 2026-12-05 — MinIO sustituido por Garage con versión fija (#48): nueva sección "Almacenamiento S3 con Garage" (decisión, `docker/garage/`, servicios `garage` y `garage-init`, variables); se retira el procedimiento manual `docker save | docker load`; `docker-compose.prod.yml`, `test-stack.sh` y perfil `garage` actualizados.
- 2026-12-05 — Versiones elegidas (#48): `dxflrs/garage:v2.1.0`, `alpine:3.20`, `axllent/mailpit:v1.21.8`.
