#!/bin/bash
# Aplica data/importacion.sql (de analisis/importar_excel.py) sobre la base de producción.
# Respalda antes con .backup y deja los archivos de la base otra vez a nombre de nobody.
#   wsl -d Debian -- bash ~/srv/ryoko/ops/importar_excel.sh
set -euo pipefail
cd ~/srv/ryoko
docker run --rm -v "$PWD/data:/d" alpine:3.23 sh -c '
  apk add -q sqlite &&
  mkdir -p /d/respaldos &&
  sqlite3 /d/ryoko.db ".backup /d/respaldos/antes-de-importar.db" &&
  sqlite3 /d/ryoko.db < /d/importacion.sql &&
  sqlite3 /d/ryoko.db "SELECT count(*) || \" consultas, \" || (SELECT count(*) FROM vuelos) || \" vuelos\" FROM consultas" &&
  chown -R 65534:65534 /d'
