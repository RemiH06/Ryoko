#!/usr/bin/env bash
# Copia fuera de Pixilate del respaldo diario de la base (README, "Backups").
# Uso: ops/respaldo-remoto.sh [--si-falta]
#
# La app ya escribe cada día una copia consistente (VACUUM INTO) en
# data/respaldos/ryoko-AAAA-MM-DD.db. Este script toma la más nueva, la comprime
# y la manda por ssh a RYOKO_RESPALDO_SSH (un Host de ~/.ssh/config, por defecto
# respaldo-ryoko). Del otro lado la llave solo puede correr un receptor que
# guarda stdin con nombre propio solo si su sha256 es el que se le pasa,
# conserva los últimos 14 y responde el sha256; si no coincide, error.
#
# --si-falta no hace nada si hoy ya se mandó una: es el de @reboot del cron.
set -euo pipefail
cd "$(dirname "$0")/.."

destino="${RYOKO_RESPALDO_SSH:-respaldo-ryoko}"
estado="$HOME/.local/state/ryoko"
marca="$estado/ultima-copia-remota"
mkdir -p "$estado"

if [ "${1:-}" = "--si-falta" ] && [ -f "$marca" ] && [ "$(date -r "$marca" +%F)" = "$(date +%F)" ]; then
  exit 0
fi

origen=$(ls -1 data/respaldos/ryoko-????-??-??.db 2>/dev/null | sort | tail -n 1 || true)
if [ -z "$origen" ]; then
  echo "$(date '+%F %T') no hay respaldo local en data/respaldos" >&2
  exit 1
fi
# Más de 2 días sin respaldo local: la app dejó de hacerlos (o no corre)
if [ $(( $(date +%s) - $(date -r "$origen" +%s) )) -gt $((48 * 3600)) ]; then
  echo "$(date '+%F %T') el respaldo más nuevo ($origen) tiene más de 48 h" >&2
  exit 1
fi

umask 077
tmp=$(mktemp /tmp/ryoko-respaldo.XXXXXX.gz)
trap 'rm -f "$tmp"' EXIT
gzip -c -n "$origen" > "$tmp"
local_sha=$(sha256sum "$tmp" | cut -d' ' -f1)
# El receptor recibe el sha esperado y descarta lo que no coincida (corte a medias)
remoto_sha=$(ssh -T "$destino" "$local_sha" < "$tmp")
if [ "$remoto_sha" != "$local_sha" ]; then
  echo "$(date '+%F %T') copia en $destino no coincide: '$remoto_sha'" >&2
  exit 1
fi
touch "$marca"
echo "$(date '+%F %T') $origen -> $destino $(du -h "$tmp" | cut -f1) verificada"
