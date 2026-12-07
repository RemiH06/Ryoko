"""Convierte los Excel del scraper viejo (data/excel/<Destino>/<Destino>.xlsx) en un
script SQL para la base de Ryoko.

    python analisis/importar_excel.py data/excel importacion.sql

Cada combinación (date_added, partida, regreso) del Excel se vuelve una consulta y
cada fila, un vuelo. Todas salieron de Guadalajara. Es idempotente: antes de
insertar borra lo observado antes de 2026, que solo puede venir de aquí (el
recolector nuevo empezó el 2026-12-07).

Se aplica con sqlite3 sobre la base (ops/importar_excel.sh lo hace en Pixilate).
Problemas conocidos del Excel: `arrival_airport` repite el aeropuerto de salida
(bug del selector viejo), así que el destino de cada vuelo se toma de la ruta.
"""

import re
import sys
from datetime import datetime, timedelta
from pathlib import Path

import pandas as pd

# Carpeta del Excel -> ruta (origen, destino, nombre, estancias, activa)
RUTAS = {
    "Tokyo": ("GDL", "/m/07dfk", "Guadalajara → Tokio", "15,22,29", 1),
    "Mexico City": ("GDL", "MEX,NLU", "Guadalajara → CDMX", "3,7", 1),
    "Portland": ("GDL", "PDX", "Guadalajara → Portland", "7", 0),
    "Tijuana": ("GDL", "TIJ", "Guadalajara → Tijuana", "7", 0),
}


def numero(texto):
    dig = re.sub(r"[^0-9]", "", str(texto))
    return int(dig) if dig else None


def kilos(texto):
    """'1,060 kg CO2e' -> 1060 (sin el 2 de CO2)"""
    m = re.search(r"([\d,]+)\s*kg", str(texto))
    return int(m.group(1).replace(",", "")) if m else None


def aerolinea(texto):
    t = str(texto)
    if t.startswith("Separate tickets"):
        return "Boletos separados"
    # "AeromexicoOperated by Aerolitoral..." -> "Aeromexico"
    return t.split("Operated by")[0].strip()[:80]


def minutos(texto):
    """'17 hr 45 min' -> 1065"""
    h = re.search(r"(\d+)\s*hr", str(texto))
    m = re.search(r"(\d+)\s*min", str(texto))
    total = (int(h.group(1)) * 60 if h else 0) + (int(m.group(1)) if m else 0)
    return total or None


def escalas(texto):
    t = str(texto).lower()
    return 0 if "nonstop" in t else numero(t)


def hora(texto):
    """'3:55 PM+1' -> ('15:55', 1)"""
    t = str(texto).replace(" ", " ").strip()
    mas = re.search(r"\+(\d+)", t)
    t = re.sub(r"\+\d+", "", t).strip()
    try:
        return datetime.strptime(t, "%I:%M %p").strftime("%H:%M"), int(mas.group(1)) if mas else 0
    except ValueError:
        return None, None


def sql(v):
    if v is None or (isinstance(v, float) and pd.isna(v)):
        return "NULL"
    if isinstance(v, (int, bool, float)):
        return str(int(v))
    return "'" + str(v).replace("'", "''") + "'"


def main(carpeta, salida):
    lineas = [
        "PRAGMA busy_timeout = 30000;",
        "PRAGMA foreign_keys = ON;",
        "BEGIN;",
        "DELETE FROM vuelos WHERE consulta_id IN (SELECT id FROM consultas WHERE observada_en < '2026-01-01');",
        "DELETE FROM consultas WHERE observada_en < '2026-01-01';",
    ]
    total = 0

    for xlsx in sorted(Path(carpeta).glob("*/*.xlsx")):
        origen, destino, nombre, estancias, activa = RUTAS[xlsx.parent.name]
        lineas.append(
            "INSERT OR IGNORE INTO rutas (nombre, origen, destino, estancias, horizonte_dias, activa, inserted_at, updated_at) "
            f"VALUES ({sql(nombre)}, {sql(origen)}, {sql(destino)}, {sql(estancias)}, 330, {activa}, "
            "strftime('%Y-%m-%dT%H:%M:%SZ','now'), strftime('%Y-%m-%dT%H:%M:%SZ','now'));"
        )
        ruta = f"(SELECT id FROM rutas WHERE origen = {sql(origen)} AND destino = {sql(destino)})"
        df = pd.read_excel(xlsx)
        df["precio"] = df["price"].map(numero)

        for (agregado, partida, regreso), grupo in df.groupby(["date_added", "partida", "regreso"]):
            # date_added es hora local de Guadalajara (UTC-6)
            obs = (datetime.strptime(str(agregado), "%Y-%m-%d %H:%M:%S") + timedelta(hours=6)).strftime("%Y-%m-%dT%H:%M:%SZ")
            s = datetime.strptime(str(partida), "%m-%d-%Y").date().isoformat()
            r = datetime.strptime(str(regreso), "%m-%d-%Y").date().isoformat()
            precios = grupo["precio"].dropna()
            lineas.append(
                "INSERT INTO consultas (ruta_id, salida, regreso, observada_en, estado, num_vuelos, precio_min) "
                f"VALUES ({ruta}, {sql(s)}, {sql(r)}, {sql(obs)}, {sql('ok' if len(precios) else 'vacio')}, "
                f"{len(precios)}, {sql(int(precios.min()) if len(precios) else None)});"
            )
            for _, f in grupo.iterrows():
                sale, _ = hora(f["departure_date"])
                llega, dias = hora(f["arrival_date"])
                lineas.append(
                    "INSERT INTO vuelos (consulta_id, aerolinea, origen, destino, sale, llega, dias_de_mas, "
                    "duracion_min, escalas, co2_kg, precio, destacado) VALUES ((SELECT max(id) FROM consultas), "
                    f"{sql(aerolinea(f['company']))}, 'GDL', {sql(destino.split(',')[0] if not destino.startswith('/') else None)}, "
                    f"{sql(sale)}, {sql(llega)}, {sql(dias)}, {sql(minutos(f['duration']))}, {sql(escalas(f['stops']))}, "
                    f"{sql(kilos(f['emissions']))}, {sql(f['precio'])}, 0);"
                )
                total += 1

    lineas.append("COMMIT;")
    Path(salida).write_text("\n".join(lineas), encoding="utf-8")
    print(f"{total} vuelos en {salida}")


if __name__ == "__main__":
    main(*sys.argv[1:3])
