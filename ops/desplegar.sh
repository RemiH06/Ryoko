#!/bin/bash
# Despliega o actualiza Ryoko en el WSL de Pixilate. Idempotente.
#   wsl -d Debian -- bash ~/srv/ryoko/ops/desplegar.sh
# La primera vez: git clone https://github.com/RemiH06/Ryoko.git ~/srv/ryoko
# Después despliega el CD de Bakery (README, "Continuous deployment"): el clon queda en un commit suelto y este
# `git pull` falla a propósito. A mano: ~/.local/lib/bakery-cd/cd.sh ryoko --aprobar
set -euo pipefail
cd ~/srv/ryoko
git pull --ff-only

# La app corre como nobody (65534) y escribe la base y los respaldos en ./data
mkdir -p data
docker run --rm -v "$PWD/data:/d" alpine:3.23 chown -R 65534:65534 /d

if [ ! -f .env ]; then
  # Secreto nuevo para este despliegue, generado aquí: no viaja por ningún otro lado
  umask 077
  {
    echo "SECRET_KEY_BASE=$(head -c 48 /dev/urandom | base64 -w0)"
    echo "PHX_HOST=${PHX_HOST:?pasa PHX_HOST la primera vez}"
    echo "RYOKO_USUARIOS=${RYOKO_USUARIOS:?pasa RYOKO_USUARIOS la primera vez}"
  } > .env
fi
chmod 600 .env

git tag -f "deploy-$(date +%Y%m%d)" >/dev/null
docker compose up -d --build
docker compose ps
