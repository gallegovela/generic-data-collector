# Garage (S3) para desarrollo, pruebas y producción propia. La imagen oficial
# solo trae el binario (sin shell), y hacen falta un healthcheck y un script
# de preparación, así que se copia a una Alpine. Versiones fijas, nunca latest.
FROM dxflrs/garage:v2.1.0 AS garage

FROM alpine:3.20
COPY --from=garage /garage /usr/local/bin/garage
# Configuración y script dentro de la imagen, no montados: en el runner el
# daemon de Docker es remoto y los bind mounts de ficheros del repositorio
# no llegan (se crean como directorios).
COPY garage.toml /etc/garage.toml
COPY init.sh /init.sh
