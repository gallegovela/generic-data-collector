# Plataforma base — Plan de pruebas

- **Requisitos:** [README.md](README.md)
- **Diseño:** [design.md](design.md)
- **Responsable:** analyst-programmer (escribe en `design` y lo ejecuta en `testPR`), architect (revisa)
- **Issues:** #48

Este plan se ejecuta en la etapa `testPR`, sobre la rama `issue-48` de la pull request (con la última rama principal fusionada) y **antes de fusionarla**. Los comandos de la aplicación van dentro del contenedor `tests` con `npm run test:stack:run -- <comando>`, y los servicios se llaman por su nombre (`web`, `postgres`, `garage`, `mailpit`), nunca `localhost`. Los casos PP-PLT-01, PP-PLT-03 y PP-PLT-04 manejan Docker directamente desde el runner (fuera de `tests`) con proyectos Compose propios, para no tocar el entorno que ya levantó el workflow. Cada caso tiene que poder ejecutarlo un agente sin intervención de una persona; lo que solo pueda comprobar una persona va en "Comprobaciones manuales".

Este plan solo cubre los criterios que añade #48 (CA-PLT-06 a CA-PLT-09). Los criterios anteriores de `platform` (CA-PLT-01 a CA-PLT-05) se comprueban con las comprobaciones generales.

## Preparación

```bash
npm run test:stack:up      # imágenes de la rama, PostgreSQL, Garage, Mailpit, garage-init, migraciones y app
```

## Comprobaciones generales

Se ejecutan siempre, en este orden, y todas tienen que terminar con código 0:

| ID | Comando |
| --- | --- |
| PP-PLT-G1 | `npm run test:stack:run -- npm run lint` |
| PP-PLT-G2 | `npm run test:stack:run -- npm run typecheck` |
| PP-PLT-G3 | `npm run test:stack:run -- npm test` |
| PP-PLT-G4 | `npm run test:stack:run -- npm run build` |
| PP-PLT-G5 | `npm run test:stack:run -- npx playwright test` (el cambio toca el almacenamiento que usan las fotos y firmas del recorrido de la demo) |

## Casos de prueba

### PP-PLT-01 — El entorno arranca descargando todo de registros públicos

- **Cubre:** CA-PLT-06, RNF-PLT-06
- **Tipo:** comando (Docker desde el runner)
- **Precondiciones:** ninguna además de la preparación (este caso levanta un segundo entorno, aislado, con otro nombre de proyecto).
- **Pasos:**
  ```bash
  # 1. Ninguna referencia a MinIO (palabra completa, para no casar con "dominio") ni a latest
  ! grep -rniw "minio" docker-compose.yml docker-compose.test.yml docker-compose.prod.yml docker scripts/test-stack.sh .env.example
  ! grep -nE "^\s*image:.*:latest|^\s*image:\s*[^:[:space:]]+\s*$" docker-compose.yml docker-compose.test.yml docker-compose.prod.yml
  ! grep -E "^FROM " docker/garage/Dockerfile | grep -E ":latest|^FROM [^: ]+( |$)"
  # 2. Quita la imagen base de Garage de la versión fijada
  IMG="$(grep -hE "^FROM dxflrs/garage" docker/garage/Dockerfile | head -n1 | awk '{print $2}')"
  docker image rm "$IMG" || true
  # 3. Entorno limpio con otro nombre de proyecto
  COMPOSE_PROJECT_NAME=formia-pp-plt-01 npm run test:stack:up 2>&1 | tee /tmp/pp-plt-01-up.log
  ! grep -Ei "pull access denied|not found" /tmp/pp-plt-01-up.log
  docker image ls --format '{{.Repository}}:{{.Tag}}' | grep -Fx "$IMG"
  # 4. Salud y almacenamiento
  COMPOSE_PROJECT_NAME=formia-pp-plt-01 npm run test:stack:run -- curl -fsS -w '\n%{http_code}\n' http://web:3000/api/health
  # 5. Se borra todo
  COMPOSE_PROJECT_NAME=formia-pp-plt-01 npm run test:stack:down
  docker ps -a --filter label=com.docker.compose.project=formia-pp-plt-01 --format '{{.Names}}'
  docker volume ls --filter label=com.docker.compose.project=formia-pp-plt-01 --format '{{.Name}}'
  ```
- **Resultado esperado:** los tres primeros `grep` no encuentran nada (ni `minio` como palabra, ni `latest`, ni `FROM` sin versión en el `Dockerfile` de Garage). `IMG` no está vacío (`FROM dxflrs/garage:<versión>` con versión fija). `test:stack:up` termina con código 0, su salida no contiene `pull access denied` ni `not found` y `IMG` vuelve a aparecer en `docker image ls`. (Limitación aceptada: no se vacía el Docker del runner; si las capas siguen en caché, `Pull complete` puede no aparecer, y esta es la cobertura de CA-PLT-06.) El `curl` imprime un JSON con `"status":"ok"` y `"storage":"ok"` y, en la última línea, `200`. Tras `down`, los dos últimos comandos no imprimen nada.

### PP-PLT-02 — Los tests de almacenamiento pasan contra Garage

- **Cubre:** CA-PLT-07
- **Tipo:** automático (Vitest de integración + Playwright)
- **Precondiciones:** ninguna además de la preparación.
- **Pasos:**
  ```bash
  npm run test:stack:run -- env STORAGE_INTEGRATION=1 npx vitest run src/server/storage/s3-storage-adapter.integration.test.ts src/server/storage/storage.integration.test.ts
  npm run test:stack:run -- env STORAGE_INTEGRATION=1 npx vitest run src/server/storage/s3-storage-adapter.integration.test.ts -t "privado"
  npm run test:stack:run -- npx playwright test e2e/field-collector-fill.spec.ts
  ```
- **Resultado esperado:** los tres comandos terminan con código 0 y sin tests omitidos (`skipped`) en los dos primeros. El segundo ejecuta al menos 1 test: sin firma, `fetch` a `http://garage:3900/formia/<clave>` devuelve 403 y con la URL firmada devuelve 200 con el mismo contenido. El e2e sube al menos una foto y una firma y pasa.

### PP-PLT-03 — `docker compose up -d` en local prepara Garage sin pasos manuales

- **Cubre:** CA-PLT-08, RF-PLT-01, RF-PLT-09
- **Tipo:** comando (Docker desde el runner)
- **Precondiciones:** ninguna además de la preparación. Usa un proyecto Compose propio, las credenciales de `.env.example` y un puerto del host libre.
- **Pasos:**
  ```bash
  export COMPOSE_PROJECT_NAME=formia-pp-plt-03 GARAGE_S3_PORT=39000 COMPOSE_PROFILES=postgres,garage
  docker compose --env-file .env.example up -d --build
  # espera acotada (máx. 120 s) a que garage-init termine
  for i in $(seq 1 60); do
    docker compose --env-file .env.example ps -a --format '{{.Service}} {{.State}}' | grep -q '^garage-init exited' && break
    sleep 2
  done
  docker compose --env-file .env.example ps -a --format '{{.Service}} {{.State}} {{.ExitCode}}'
  docker compose --env-file .env.example logs --no-color garage-init
  # el puerto publicado queda en el Docker-in-Docker del runner: se comprueba desde dentro de la red Compose
  docker compose --env-file .env.example exec -T garage sh -c 'wget -S -O /dev/null http://garage:3900/formia/no-existe 2>&1 | grep 403'
  docker compose --env-file .env.example run --rm --entrypoint garage garage-init -c /etc/garage.toml -h garage:3901 bucket info formia
  docker compose --env-file .env.example down -v --remove-orphans --rmi local
  ```
- **Resultado esperado:** `up -d` termina con código 0 sin pasos intermedios. En `ps -a`, `garage` está `running`, y `garage-init` está `exited` con código `0`. La petición sin firma hecha desde dentro de la red Compose devuelve `403` (el bucket es privado y el servidor responde; el `grep 403` termina con código 0). La subida real contra `localhost:3900` queda en la comprobación manual. `bucket info formia` termina con código 0 y su salida contiene la `S3_ACCESS_KEY` de `.env.example` con permisos de lectura y escritura. `down` termina con código 0.

### PP-PLT-04 — La preparación de Garage es idempotente

- **Cubre:** CA-PLT-09, RF-PLT-09
- **Tipo:** comando (Docker desde el runner)
- **Precondiciones:** entorno levantado por la preparación (primera ejecución de `test:stack:up`).
- **Pasos:**
  ```bash
  npm run test:stack:up
  npm run test:stack:up
  npm run test:stack:run -- curl -fsS -w '\n%{http_code}\n' http://web:3000/api/health
  npm run test:stack:run -- env STORAGE_INTEGRATION=1 npx vitest run src/server/storage/s3-storage-adapter.integration.test.ts
  ```
- **Resultado esperado:** las dos ejecuciones adicionales de `test:stack:up` terminan con código 0 y la salida de `garage-init` no contiene `Error` (puede decir que el layout, la clave o el bucket ya existen). El `curl` devuelve `"status":"ok"` y `200`; el test de integración termina con código 0 (la clave y el bucket siguen funcionando tras repetir la preparación).

## Comprobaciones manuales

- [ ] En una máquina con `.env` copiado de `.env.example`, `docker compose up -d` y `npm run dev`: subir una foto y una firma en un formulario publicado y verlas en la ficha de la respuesta (las URLs firmadas se abren desde el navegador contra `localhost:3900`) — Cubre: CA-PLT-08.
- [ ] README raíz y `CLAUDE.md` no mencionan ya MinIO ni su consola `:9001`, y el README avisa de que quien tenga datos en el volumen `minio-data` los pierde — Cubre: RF-PLT-01.

## Limpieza

```bash
npm run test:stack:down     # en testPR y module-test lo hace el workflow
docker compose -p formia-pp-plt-01 down -v --remove-orphans --rmi local
docker compose -p formia-pp-plt-03 down -v --remove-orphans --rmi local
```

## Historial de cambios

- 2026-12-05 — Revisión del arquitecto (#48): PP-PLT-03 comprueba el 403 desde dentro de la red Compose y espera con bucle acotado; PP-PLT-01 usa `grep -w`, revisa el `FROM` del `Dockerfile` y exige código 0 sin `pull access denied`/`not found` (#48)
- 2026-12-05 — Plan de pruebas inicial: casos PP-PLT-01 a PP-PLT-04 para CA-PLT-06 a CA-PLT-09 (#48)
