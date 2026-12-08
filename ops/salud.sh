#!/usr/bin/env bash
# Salud de Ryoko para Bakery (README, "Continuous deployment"). Lo corren dos cosas con el mismo SALUD:
#   - cd.sh tras desplegar (con CD_INICIO): solo la web y el contenedor. Una pausa del recolector por Google no es
#     culpa del commit y no debe revertirlo.
#   - salud.sh cada 5 min (sin CD_INICIO): además el recolector (/salud/recolector). Si falla, el agente de Bakery
#     avisa por ntfy.
# El último renglón es el resumen que muestra el panel.
set -uo pipefail
cd "$(dirname "$0")/.."

# Intentos de 2 s: tras desplegar, el healthcheck de Docker tarda hasta 30 s en pasar; en la revisión
# periódica basta poco (salud.sh corta a los 2 min)
espera=$([[ -n "${CD_INICIO:-}" ]] && echo 90 || echo 5)
w="" h=""
for _ in $(seq "$espera"); do
  w=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8007/salud)
  h=$(docker compose ps --format "{{.Health}}" ryoko)
  [[ $w == 200 && $h == healthy ]] && break
  sleep 2
done
[[ $w == 200 && $h == healthy ]] || { echo "web $w, contenedor ${h:-sin contenedor}"; exit 1; }

[[ -n "${CD_INICIO:-}" ]] && { echo "web y contenedor bien"; exit 0; }

r=$(curl -s -w "\n%{http_code}" http://127.0.0.1:8007/salud/recolector)
echo "${r%$'\n'*}"
[[ "${r##*$'\n'}" == 200 ]]
