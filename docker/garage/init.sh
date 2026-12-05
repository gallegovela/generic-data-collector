#!/bin/sh
# Prepara Garage de forma idempotente: layout, clave S3 y bucket.
# Variables: S3_ACCESS_KEY (GK + 24 hex), S3_SECRET_KEY (64 hex), S3_BUCKET.
set -eu

: "${S3_ACCESS_KEY:?S3_ACCESS_KEY es obligatoria}"
: "${S3_SECRET_KEY:?S3_SECRET_KEY es obligatoria}"
: "${S3_BUCKET:?S3_BUCKET es obligatoria}"

# Sin -h: el CLI usa rpc_public_addr (garage:3901) del garage.toml y la clave
# del nodo que lee del volumen de metadatos (montado en /var/lib/garage).
g() {
  garage -c /etc/garage.toml "$@"
}

# Ejecuta un comando y, si falla, muestra cuál era y sale con error.
run() {
  "$@" || { echo "init.sh: ha fallado: $*" >&2; exit 1; }
}

# 1. Esperar a que Garage responda.
i=0
until g status >/dev/null 2>&1; do
  i=$((i + 1))
  if [ "$i" -gt 60 ]; then
    echo "init.sh: Garage no responde tras 60 s" >&2
    exit 1
  fi
  sleep 1
done

# 2. Id del nodo (primera columna de la fila del nodo).
node_id="$(g status | awk '/^[0-9a-f]{16}/ { print $1; exit }')"
if [ -z "$node_id" ]; then
  echo "init.sh: no se ha podido obtener el id del nodo" >&2
  exit 1
fi

# 3. Layout: solo si el nodo no tiene rol.
if g status | grep -q 'NO ROLE ASSIGNED'; then
  run g layout assign -z dc1 -c 1G "$node_id"
  current="$(g layout show | sed -n 's/.*[Cc]urrent cluster layout version: *\([0-9][0-9]*\).*/\1/p' | head -n 1)"
  current="${current:-0}"
  run g layout apply --version "$((current + 1))"
  i=0
  while g status | grep -q 'NO ROLE ASSIGNED'; do
    i=$((i + 1))
    if [ "$i" -gt 60 ]; then
      echo "init.sh: el layout no se ha aplicado tras 60 s" >&2
      exit 1
    fi
    sleep 1
  done
fi

# 4. Clave S3.
if ! g key info "$S3_ACCESS_KEY" >/dev/null 2>&1; then
  run g key import --yes "$S3_ACCESS_KEY" "$S3_SECRET_KEY" -n formia-dev
fi

# 5. Bucket.
if ! g bucket info "$S3_BUCKET" >/dev/null 2>&1; then
  run g bucket create "$S3_BUCKET"
fi

# 6. Permisos (repetirlo no falla).
run g bucket allow --read --write --owner "$S3_BUCKET" --key "$S3_ACCESS_KEY"

# 7. Hecho.
echo "init.sh: Garage listo (bucket $S3_BUCKET)"
